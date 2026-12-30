import Foundation
import Combine
import SwiftUI
import UIKit

@MainActor
extension ConversationStore {

    // MARK: - 空白会话复用与遗留重复 blank 清理（只增量；不改 send / 事件解析 / 已有 RPC 语义）

    /// 路径比较用的规范化：standardize + 解析符号链接（iOS 上 /var 与 /private/var 等别名统一），再去掉末尾斜杠。
    nonisolated static func normalizedSessionPath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var value = (trimmed as NSString).standardizingPath
        let resolved = URL(fileURLWithPath: value).resolvingSymlinksInPath().path
        if !resolved.isEmpty { value = resolved }
        while value.count > 1, value.hasSuffix("/") { value.removeLast() }
        return value
    }

    /// 本地工作区路径守卫：只接受当前 App 数据根（Application Support/harness-mobile）内的路径。
    /// 重装/换签名后容器 UUID 会变，旧容器路径须拒绝，避免 session/create 传旧 cwd 触发 EPERM。
    nonisolated static func isPathInCurrentAppData(_ path: String) -> Bool {
        let root = ConversationStore.normalizedSessionPath(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("harness-mobile", isDirectory: true).path
        )
        let candidate = ConversationStore.normalizedSessionPath(path)
        guard !root.isEmpty, !candidate.isEmpty else { return false }
        return candidate == root || candidate.hasPrefix(root + "/")
    }

    /// 重新读取工作区视图（官方 workspace/create 对同一路径幂等，返回最新 sessionIds）并合并进 workspaces。
    /// 用于在复用空白 / 清理前拿到准确的官方 workspace.sessionIds（session/list 项本身不带 workspaceId）。
    internal func refreshWorkspaceView(_ client: ChatTransport, path: String) async -> WorkspaceRow? {
        guard !path.isEmpty else { return nil }
        guard let raw = try? await client.call("workspace/create", args: ["request": ["path": path]]),
              let value = raw as? JSONObject,
              let view = value["workspace"] as? JSONObject,
              let row = parseWorkspace(view) else { return nil }
        if let index = workspaces.firstIndex(where: { $0.id == row.id }) { workspaces[index] = row }
        else { workspaces.append(row) }
        return row
    }

    /// 会话是否属于目标工作区：优先官方 workspace.sessionIds，其次会话 cwd 与工作区路径一致。
    private func sessionBelongsToWorkspace(_ row: SessionRow, workspace: WorkspaceRow) -> Bool {
        if workspace.sessionIds.contains(row.id) { return true }
        let target = ConversationStore.normalizedSessionPath(workspace.path)
        guard !target.isEmpty, let cwd = row.cwd else { return false }
        return ConversationStore.normalizedSessionPath(cwd) == target
    }

    /// 新鲜读取官方 session/list 并同步到 sessions（创建前拿最新 blank 标记 / 清理前核对）。
    /// 失败返回 nil：不覆盖现有 sessions、不写 errorText，由调用方决定安全回退。
    internal func fetchFreshSessionRows(_ client: ChatTransport) async -> [SessionRow]? {
        do {
            let args: JSONObject = ["_request": [:]]
            guard let value = try await client.call("session/list", args: args) as? JSONObject else { return nil }
            var rows: [SessionRow] = []
            for item in value["items"] as? [JSONObject] ?? [] {
                guard let id = item["sessionId"] as? String else { continue }
                var title = "新会话"
                if let projections = item["projections"] as? JSONObject,
                   let values = projections["values"] as? JSONObject,
                   let t = values["title"] as? String, !t.isEmpty { title = t }
                rows.append(SessionRow(id: id, title: title,
                                       running: (item["running"] as? Bool) ?? false,
                                       cwd: item["cwd"] as? String,
                                       updatedAt: (item["updatedAt"] as? Double) ?? 0,
                                       blank: (item["blank"] as? Bool) ?? false))
            }
            sessions = rows
            if let sid = sessionId, let current = rows.first(where: { $0.id == sid }) { currentTitle = current.title }
            return rows
        } catch {
            return nil
        }
    }

    /// 创建或复用空白会话（setUp / startNewSession / refreshAfterProviderChange 共用）：
    /// 1. 先 fresh session/list 拿最新 blank 标记（已发过消息的会话不能靠陈旧数组判断）；
    /// 2. 目标工作区：显式 requestedWorkspace 优先；否则若当前会话仍为 blank，沿用它所属工作区（切预设 / 新建复用当前空白）；
    ///    否则回退默认工作区；
    /// 3. 候选 = blank、未归档、未运行、属于目标工作区（workspace.sessionIds 优先，其次 cwd 匹配）；
    ///    按「工作区成员优先 → 当前空白优先 → updatedAt 新优先」选择一个，把其 id 放入 request.sessionId；
    /// 4. 官方对可复用空白返回同一 id（允许同时更新 agentPreset），不可复用时返回新 id；返回最终 sid。
    /// 若 session/list 刷新失败，则本次不传 sessionId（安全回退为新铸一个），避免基于陈旧 blank 标记误复用。
    private func createOrReuseBlankSession(client: ChatTransport,
                                           requestedWorkspace: WorkspaceRow?,
                                           workdir: String,
                                           agentPreset: String) async throws -> String {
        let freshRows = await fetchFreshSessionRows(client)
        let rows = freshRows ?? []
        let currentRow = rows.first(where: { $0.id == sessionId })
        let currentBlankWorkspace: WorkspaceRow? = {
            guard let currentRow, currentRow.blank else { return nil }
            if let byMember = workspaces.first(where: { $0.sessionIds.contains(currentRow.id) }) { return byMember }
            let cwd = ConversationStore.normalizedSessionPath(currentRow.cwd ?? "")
            guard !cwd.isEmpty else { return nil }
            return workspaces.first(where: { ConversationStore.normalizedSessionPath($0.path) == cwd })
        }()
        let isLocalTransport = client.defaultWorkspacePath != nil
        // 本地引擎只接受当前容器路径；远程 transport 无本地默认路径，语义不变。
        func usableWorkspace(_ row: WorkspaceRow?) -> WorkspaceRow? {
            guard let row else { return nil }
            if !isLocalTransport { return row }
            return ConversationStore.isPathInCurrentAppData(row.path) ? row : nil
        }
        let defaultWorkspace = usableWorkspace(workspaces.first(where: { $0.id == defaultWorkspaceId }))
            ?? workspaces.compactMap { usableWorkspace($0) }.first
        var targetWorkspace = usableWorkspace(requestedWorkspace) ?? usableWorkspace(currentBlankWorkspace) ?? defaultWorkspace
        if let target = targetWorkspace, !target.path.isEmpty,
           let refreshed = await refreshWorkspaceView(client, path: target.path) {
            targetWorkspace = refreshed
        }

        var reusableID: String?
        if freshRows != nil {
            let archived = archivedSessionIDs
            let members = Set(targetWorkspace?.sessionIds ?? [])
            let candidates = rows.filter { row in
                guard row.blank, !row.running, !archived.contains(row.id), !excludedBlankSessionIDs.contains(row.id) else { return false }
                if let targetWorkspace { return sessionBelongsToWorkspace(row, workspace: targetWorkspace) }
                // 没有任何工作区记录（cwd fallback）：只复用 cwd 与本次 workdir 一致的空白。
                // 远程 transport 没有本地默认 workdir 时为空，避免误匹配空路径。
                guard !workdir.isEmpty, let cwd = row.cwd else { return false }
                return ConversationStore.normalizedSessionPath(cwd) == ConversationStore.normalizedSessionPath(workdir)
            }
            reusableID = candidates.sorted { a, b in
                let aMember = members.contains(a.id)
                let bMember = members.contains(b.id)
                if aMember != bMember { return aMember }
                let aCurrent = a.id == sessionId
                let bCurrent = b.id == sessionId
                if aCurrent != bCurrent { return aCurrent }
                return a.updatedAt > b.updatedAt
            }.first?.id
        }

        var request: JSONObject = ["agentPreset": agentPreset]
        if let targetWorkspace { request["workspaceId"] = targetWorkspace.id }
        else { request["cwd"] = workdir }
        if let reusableID { request["sessionId"] = reusableID }
        let created = try await client.call("session/create", args: ["request": request]) as? JSONObject
        guard let sid = created?["sessionId"] as? String, !sid.isEmpty else {
            throw WebEngineError(message: "官方会话创建失败")
        }
        return sid
    }

    /// 启动加载后的 best-effort 清理：只归档本 App 默认工作区内多余的历史 blank。
    /// 保留一个：优先当前 blank，否则 updatedAt 最新的；绝不归档非 blank / 运行中 / 其他工作区 / 当前会话。
    /// 读取或归档失败都静默跳过（不阻塞启动、不写 errorText），只有成功的会话才计入 archivedSessionIDs。
    private func cleanupDuplicateBlankSessions() async {
        guard !didRunBlankCleanup, let client else { return }
        didRunBlankCleanup = true
        guard var workspace = workspaces.first(where: { $0.id == defaultWorkspaceId })
            ?? workspaces.first(where: { $0.id == workspaceForNewSession }) else { return }
        if client.defaultWorkspacePath != nil && !ConversationStore.isPathInCurrentAppData(workspace.path) { return }
        if !workspace.path.isEmpty, let refreshed = await refreshWorkspaceView(client, path: workspace.path) {
            workspace = refreshed
        }
        guard let freshRows = await fetchFreshSessionRows(client) else { return }
        let archivedBefore = archivedSessionIDs
        let blanks = freshRows.filter { row in
            row.blank && !row.running && !archivedBefore.contains(row.id)
                && !excludedBlankSessionIDs.contains(row.id)
                && sessionBelongsToWorkspace(row, workspace: workspace)
        }
        guard blanks.count > 1 else { return }
        let keeper: SessionRow
        if let current = blanks.first(where: { $0.id == sessionId }) {
            keeper = current
        } else {
            keeper = blanks.max(by: { $0.updatedAt < $1.updatedAt }) ?? blanks[0]
        }
        let targets = blanks.filter { $0.id != keeper.id }
        var archivedNow = archivedBefore
        var archivedIDs: [String] = []
        for row in targets {
            // 任何时刻都不归档当前会话（清理等待期间用户可能已切到某个旧 blank）。
            if row.id == sessionId { continue }
            do {
                let value = try await client.call("workspace/archiveSession", args: ["request": ["sessionId": row.id]]) as? JSONObject
                if let archived = value?["archivedSessionIds"] as? [String] {
                    archivedNow = Set(archived)
                } else {
                    archivedNow.insert(row.id)
                }
                archivedIDs.append(row.id)
            } catch {
                // best-effort：单条归档失败忽略，不影响其余与聊天。
                continue
            }
        }
        guard !archivedIDs.isEmpty else { return }
        archivedSessionIDs = archivedNow
        for archivedID in archivedIDs { clearDraft(for: archivedID) }
        let removed = Set(archivedIDs)
        sessions.removeAll { removed.contains($0.id) }
    }

    func configuredProviders() async -> [String] {
        guard let client, let described = try? await client.call("settings/describe") as? JSONObject else { return [] }
        for ns in described["namespaces"] as? [JSONObject] ?? [] where ns["ns"] as? String == "llm-pi-ai" {
            if let value = ns["value"] as? JSONObject, let providers = value["providers"] as? JSONObject {
                return providers.keys.sorted()
            }
        }
        return []
    }

    func loadSessions() async {
        _ = await reloadSessionsForDrawer()
    }

    /// 抽屉刷新专用：只有 `session/list` 成功解析才返回 true，供缓存首帧提交判断。
    @discardableResult
    func reloadSessionsForDrawer() async -> Bool {
        guard let client else { return false }
        do {
            let args: JSONObject = ["_request": [:]]
            let value = try await client.call("session/list", args: args) as? JSONObject
            guard let items = value?["items"] as? [JSONObject] else { return false }
            var rows: [SessionRow] = []
            for item in items {
                guard let id = item["sessionId"] as? String else { continue }
                var title = "新会话"
                if let projections = item["projections"] as? JSONObject,
                   let values = projections["values"] as? JSONObject,
                   let t = values["title"] as? String, !t.isEmpty { title = t }
                rows.append(SessionRow(id: id, title: title,
                                       running: (item["running"] as? Bool) ?? false,
                                       cwd: item["cwd"] as? String,
                                       updatedAt: (item["updatedAt"] as? Double) ?? 0,
                                       blank: (item["blank"] as? Bool) ?? false))
            }
            sessions = rows
            if let sid = sessionId, let current = rows.first(where: { $0.id == sid }) { currentTitle = current.title }
            return true
        } catch {
            errorText = error.localizedDescription
            return false
        }
    }

    /// 创建/复用空白会话并完整打开 follow 后返回 true；早退、被取代或失败返回 false。
    @discardableResult
    func startNewSession(in workspace: WorkspaceRow? = nil) async -> Bool {
        guard let client, let mux, let choice = selectedModel, !isSending else { return false }
        let generation = nextLocalNavigationGeneration()
        errorText = nil
        do {
            let workdir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("harness-mobile/workspace", isDirectory: true).path
            // 显式指定工作区时以它为目标；否则由 helper 优先复用当前空白会话（含切预设场景），
            // 当前不是空白时回退到默认工作区。已有空白会话时不会再多铸一行。
            let sid = try await createOrReuseBlankSession(client: client,
                                                          requestedWorkspace: workspace,
                                                          workdir: workdir,
                                                          agentPreset: selectedPreset)
            // 期间若有更新的 switchSession / startNewSession，放弃本次迟到写入与 follow。
            guard localNavigationGeneration == generation else { return false }
            if let workspace {
                // 显式选择工作区后同步 defaultWorkspaceId，让空态胶囊标题与 ✓ 立即更新。
                defaultWorkspaceId = workspace.id
            }
            // 提交点：代次仍为本次才写共享状态并切换 follow。
            followTask?.cancel()
            activeFollowSessionID = nil
            resetHistoryState()
            sessionId = sid; messages = []; toolCalls = [:]; liveAssistantId = nil; pendingApproval = nil; currentTitle = "新会话"
            pendingBusySends.removeAll()
            activityItems = []; activityIndexByCallId = [:]; reasoningIndex = nil; turnStartedAt = nil; turnEndedAt = nil; lastTurnFailed = false
            resetSessionStats()
            slashCommands = []
            try await applyModel(choice, effort: selectedEffort)
            guard localNavigationGeneration == generation else { return false }
            try await openFollow(mux, sessionId: sid, expectedGeneration: generation)
            guard localNavigationGeneration == generation else { return false }
            markLocalNavigationCommitted(sessionID: sid)
            isReady = true
            await loadSessions()
            await refreshSlashCommands()
            return true
        } catch {
            // 提交后失败：清掉半初始化 sessionId，避免墓碑并允许同 id 重试。
            if localNavigationGeneration == generation { rollbackLocalNavigation() }
            errorText = error.localizedDescription
            return false
        }
    }

    /// 打开已有会话；已完成返回 .completed，被更新导航取代返回 .superseded，早退或失败返回 .failed。
    @discardableResult
    func switchSession(_ id: String) async -> LocalNavigationResult {
        guard let client, let mux, !isSending else { return .failed }
        if sessionId == id, activeFollowSessionID == id { return .completed }
        let generation = nextLocalNavigationGeneration()
        errorText = nil
        followTask?.cancel()
        activeFollowSessionID = nil
        resetHistoryState()
        sessionId = id; messages = []; toolCalls = [:]; liveAssistantId = nil; pendingApproval = nil
        pendingBusySends.removeAll()
        activityItems = []; activityIndexByCallId = [:]; reasoningIndex = nil; turnStartedAt = nil; turnEndedAt = nil; lastTurnFailed = false
        resetSessionStats()
        slashCommands = []
        currentTitle = sessions.first(where: { $0.id == id })?.title ?? "新会话"
        do {
            if let choice = selectedModel { try await applyModel(choice, effort: selectedEffort) }
            guard localNavigationGeneration == generation else { return .superseded }
            try await openFollow(mux, sessionId: id, expectedGeneration: generation)
            guard localNavigationGeneration == generation else { return .superseded }
            markLocalNavigationCommitted(sessionID: id)
            isReady = true
            await refreshSlashCommands()
            return .completed
        } catch {
            if localNavigationGeneration == generation { rollbackLocalNavigation() }
            errorText = error.localizedDescription
            return .failed
        }
    }

    // MARK: - 官方会话管理（rename / fork / archive / pin / search）

    func renameSession(id: String, title: String) async {
        guard let client else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let args: JSONObject = ["request": ["sessionId": id, "title": trimmed]]
            _ = try await client.call("session/rename", args: args)
            if let index = sessions.firstIndex(where: { $0.id == id }) {
                let old = sessions[index]
                sessions[index] = SessionRow(id: old.id, title: trimmed, running: old.running, cwd: old.cwd, updatedAt: old.updatedAt, blank: old.blank)
            }
            if sessionId == id { currentTitle = trimmed }
        } catch { errorText = error.localizedDescription }
    }

    @discardableResult
    func forkSession(id: String) async -> String? {
        guard let client else { return nil }
        do {
            let args: JSONObject = ["request": ["sessionId": id]]
            let value = try await client.call("session/fork", args: args) as? JSONObject
            guard let child = value?["sessionId"] as? String else { return nil }
            await loadSessions()
            return child
        } catch {
            errorText = error.localizedDescription
            return nil
        }
    }

    func archiveSession(id: String, stopActivity: Bool = false) async {
        guard let client else { return }
        do {
            var request: JSONObject = ["sessionId": id]
            if stopActivity { request["stopActivity"] = true }
            let value = try await client.call("workspace/archiveSession", args: ["request": request]) as? JSONObject
            if let archived = value?["archivedSessionIds"] as? [String] { archivedSessionIDs = Set(archived) }
            // 归档会话（无论是否当前）对应草稿一并清理。
            clearDraft(for: id)
            pendingBusySends.removeAll { $0.sessionID == id }
            if sessionId == id {
                // 当前会话归档后回到空白新会话状态
                resetHistoryState()
                errorText = nil
                sessionId = nil; messages = []; currentTitle = "新会话"; isReady = false
                activityItems = []; activityIndexByCallId = [:]; reasoningIndex = nil; turnStartedAt = nil; turnEndedAt = nil; lastTurnFailed = false
                resetSessionStats()
                slashCommands = []
                followTask?.cancel()
            }
            await loadSessions()
        } catch { errorText = error.localizedDescription }
    }


}
