import SwiftUI
import UIKit

@MainActor
final class RemoteConnectionState: ObservableObject {
    @Published private(set) var status: RemoteConnectionStatus
    @Published internal(set) var sessions: [RemoteSessionRow] = []
    @Published internal(set) var workspaceGroups: [RemoteWorkspaceGroup] = []
    /// workspaces 拉取/解析失败时，会话仍照常展示为「未分组」；此处保留可读的降级说明。
    @Published private(set) var workspaceGroupingNotice: String?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var needsRepair = false
    /// 已归档会话（只读列表 + 恢复入口）；归档请求失败只降级提示，不阻塞活跃列表。
    @Published internal(set) var archivedSessions: [RemoteSessionRow] = []
    /// 活跃 + 已归档合并后按 `/workspaces` 的 sessionIds 分组：归档行留在原工作区原位，未归属才进「未分组」。
    @Published internal(set) var combinedWorkspaceGroups: [RemoteWorkspaceGroup] = []
    @Published private(set) var archivedGroupingNotice: String?
    /// `/workspaces` 的权威工作区项（含无会话工作区、sessionIds 与可用目录）；由每次 listWorkspaces 结果更新。
    @Published internal(set) var workspaceItems: [RemoteWorkspaceItem] = []
    /// 已保存凭据的权限位；nil 表示未知（旧宿主/旧凭据无 permissions 字段），不得据此画假能力；不写日志。
    @Published internal(set) var grantedPermissions: Set<String>?
    /// 统一远程写动作进行中状态；可用 `isWritePending(sessionID:)` / `isWritePending(workspaceID:)` 查询。
    @Published internal(set) var pendingWriteKeys: Set<RemoteWriteKey> = []
    /// 最近一次归档因 `workspace/session-active` 被拒绝时的结构化确认信息；nil 表示无需确认。
    @Published internal(set) var sessionActivePrompt: RemoteSessionActivePrompt?
    @Published internal(set) var isRestoringSessionID: String?
    /// 统一远程动作提示（保留 archivedAction* 名称兼容根页 `remoteArchivedNotices`；现在覆盖全部写动作与恢复）。
    @Published internal(set) var archivedActionError: String?
    @Published internal(set) var archivedActionSuccess: String?
    /// 当前线路最近一次公开 /health 延迟探测结果。
    @Published private(set) var currentLineProbe: RemoteLineProbeState = .idle
    /// 最近 3 次真实应答延迟的滚动平均（OpenCode ConnectionCard 口径）；不推断业务在线。
    @Published private(set) var recentLatencies: [Int] = []
    /// 自动选线状态与最佳可达延迟。
    @Published private(set) var isAutoSelecting = false
    @Published private(set) var bestAutoProbe: RemoteLineProbeState = .idle
    @Published private(set) var autoSelectionNotice: String?

    private static let latencyWindow = 3

    var rollingLatencyMS: Int? {
        guard !recentLatencies.isEmpty else { return nil }
        return Int(recentLatencies.reduce(0, +) / recentLatencies.count)
    }

    /// 统一提示别名（与 archivedAction* 同源，便于新调用方使用；不破坏现有根页读取旧名）。
    var actionError: String? { archivedActionError }
    var actionSuccess: String? { archivedActionSuccess }
    var isPerformingWrite: Bool { !pendingWriteKeys.isEmpty }
    /// 远程新建工作区进行中（覆盖 POST workspace/create + 可选 rename + fresh 刷新）。
    var isCreatingWorkspace: Bool { pendingWriteKeys.contains(.newWorkspace) }

    /// 清除统一成功提示（供 frontend 自动隐藏其他非新建会话成功提示）；失败提示保留。
    func clearActionSuccess() {
        archivedActionSuccess = nil
    }

    /// 查询某会话是否有远程写动作在途。
    func isWritePending(sessionID: String) -> Bool {
        pendingWriteKeys.contains(.session(sessionID))
    }

    /// 查询某工作区是否有远程写动作在途。
    func isWritePending(workspaceID: String) -> Bool {
        pendingWriteKeys.contains(.workspace(workspaceID))
    }

    /// 某项权限是否已知具备；nil 表示未知（旧凭据/未载入），调用方应保守处理。
    func permissionGranted(_ permission: String) -> Bool? {
        guard let grantedPermissions else { return nil }
        return grantedPermissions.contains(permission)
    }

    /// 清除「会话运行中，停止并归档确认」提示（弹窗关闭/取消/重试或切换状态后调用）。
    func clearSessionActivePrompt() {
        sessionActivePrompt = nil
    }

    func recordLatency(_ ms: Int) {
        recentLatencies = Array((recentLatencies + [ms]).suffix(Self.latencyWindow))
    }

    internal var client: AIHubDirectClient?
    private var loadToken = UUID()
    /// 仅在重新配对/移除/断开时轮换；写后刷新不因普通 loadToken 变化被误判为过期。
    internal var sessionGeneration = UUID()
    private var autoSelectGeneration = UUID()

    enum RemoteRefreshMode {
        case load(priorWasOnline: Bool)
        case writeRefresh
    }

    enum RemoteRefreshOutcome {
        case success
        case partial(String)
        case needsRepair
        case permissionDenied(String)
        case failed(String)
        case stale
    }

    enum RefreshValidity {
        case load(UUID)
        case write(UUID)
    }

    internal struct ForkRetryToken {
        let requestID: String
        let createdAt: Date
    }

    /// 写后/显式刷新的串行队列尾：每次请求都排在当前尾之后，保证并发刷新不互相吞且写后刷新一定在写成功之后开始。
    private var refreshTail: (id: UUID, task: Task<RemoteRefreshOutcome, Never>)?
    internal var forkRetryTokens: [String: ForkRetryToken] = [:]
    /// 插件幂等缓存 5 分钟；这里保守 4 分钟内重试 fork 复用同一 requestId。
    internal static let forkRetryTTL: TimeInterval = 240

    init(hasCredential: Bool, grantedPermissions: Set<String>? = nil) {
        self.status = hasCredential ? .disconnected : .unpaired
        self.grantedPermissions = grantedPermissions
    }

    static func permissionSet(from permissions: [String]?) -> Set<String>? {
        guard let permissions else { return nil }
        return Set(permissions)
    }

    private static func permissions(in credentials: AIHubPairedCredentials?) -> Set<String>? {
        guard let credentials else { return nil }
        return permissionSet(from: credentials.permissions)
    }

    func markPaired(profileID: UUID? = nil) {
        loadToken = UUID()
        sessionGeneration = UUID()
        refreshTail = nil
        client = nil
        isLoading = false
        pendingWriteKeys = []
        sessionActivePrompt = nil
        forkRetryTokens = [:]
        sessions = []
        workspaceItems = []
        workspaceGroups = []
        combinedWorkspaceGroups = []
        workspaceGroupingNotice = nil
        archivedSessions = []
        archivedGroupingNotice = nil
        isRestoringSessionID = nil
        archivedActionError = nil
        archivedActionSuccess = nil
        if let profileID {
            grantedPermissions = Self.permissions(in: AIHubPairedCredentials.load(profileID: profileID.uuidString))
        } else {
            grantedPermissions = nil
        }
        currentLineProbe = .idle
        isAutoSelecting = false
        bestAutoProbe = .idle
        recentLatencies = []
        autoSelectionNotice = nil
        autoSelectGeneration = UUID()
        errorMessage = nil
        needsRepair = false
        status = .disconnected
    }

    /// 离开详情页时释放客户端引用；无持久连接，但保留上次 `.online` 与列表作为“上次在线”展示，下次进入重新读取。
    func disconnect() {
        loadToken = UUID()
        sessionGeneration = UUID()
        refreshTail = nil
        client = nil
        isLoading = false
        pendingWriteKeys = []
        sessionActivePrompt = nil
        isRestoringSessionID = nil
        archivedActionError = nil
        archivedActionSuccess = nil
        currentLineProbe = .idle
        isAutoSelecting = false
        autoSelectionNotice = nil
        autoSelectGeneration = UUID()
        if status == .connecting { status = .disconnected }
    }

    /// 当前线路延迟展示（只读探测，不影响 E2EE 状态）；失败仅更新探测状态，不覆盖会话错误。
    func probeCurrentLine(profile: ConnectionProfile) async {
        guard let url = profile.resolvedBaseURL else {
            currentLineProbe = .failed("地址无效")
            return
        }
        currentLineProbe = .measuring
        let instanceId = profile.instanceId ?? AIHubPairedCredentials.load(profileID: profile.id.uuidString)?.instanceId
        switch await AIHubDirectClient.probeHealth(baseURL: url, instanceId: instanceId) {
        case .success(let ms):
            currentLineProbe = .ok(ms)
            recordLatency(ms)
        case .failure(let error):
            currentLineProbe = .failed(Self.shortProbeFailure(error))
        }
    }

    func setCurrentLineProbe(_ probe: RemoteLineProbeState) {
        currentLineProbe = probe
    }

    /// 并发探测全部候选，失败隔离；结果按候选 urlString 索引。中转探测需带 instanceId 路由。
    static func probeLines(_ lines: [RemoteNetworkLine], instanceId: String?) async -> [String: RemoteLineProbeState] {
        return await withTaskGroup(of: (String, RemoteLineProbeState).self) { group in
            for line in lines {
                group.addTask {
                    guard let url = line.url else {
                        return (line.id, RemoteLineProbeState.failed("地址无效"))
                    }
                    switch await AIHubDirectClient.probeHealth(baseURL: url, instanceId: instanceId) {
                    case .success(let ms): return (line.id, RemoteLineProbeState.ok(ms))
                    case .failure(let error):
                        return (line.id, RemoteLineProbeState.failed(shortProbeFailure(error)))
                    }
                }
            }
            var result: [String: RemoteLineProbeState] = [:]
            for await (id, state) in group { result[id] = state }
            return result
        }
    }

    /// 自动模式：直连类（lan/direct/ipv6/nil）优先，直连全不可达才回落到中转/Cloudflare/provider；
    /// 直连恢复时即便当前在中转/Cloudflare 且更快，也会切回直连；25ms 防抖避免同类线路来回切。
    func autoSelectBestLine(profile: ConnectionProfile, registry: ConnectionRegistry) async {
        guard !isAutoSelecting, !isLoading, profile.lineMode == .automatic else { return }
        let token = UUID()
        autoSelectGeneration = token
        isAutoSelecting = true
        autoSelectionNotice = nil
        defer { if autoSelectGeneration == token { isAutoSelecting = false } }

        let lines = profile.resolvedCandidateLines()
        guard !lines.isEmpty else {
            bestAutoProbe = .failed("无可用线路")
            currentLineProbe = .failed("无可用线路")
            return
        }
        bestAutoProbe = .measuring
        let instanceId = profile.instanceId ?? AIHubPairedCredentials.load(profileID: profile.id.uuidString)?.instanceId
        let probes = await Self.probeLines(lines, instanceId: instanceId)
        guard autoSelectGeneration == token, !Task.isCancelled else { return }

        func reachable(_ pool: [RemoteNetworkLine]) -> [(line: RemoteNetworkLine, ms: Int)] {
            return pool.compactMap { line -> (line: RemoteNetworkLine, ms: Int)? in
            guard case .ok(let ms) = probes[line.id] else { return nil }
            return (line, ms)
            }.sorted { $0.ms < $1.ms }
        }

        let directLines = lines.filter { $0.kind == nil || $0.kind == .unknown || $0.kind?.isDirectish == true }
        let fallbackLines = lines.filter {
            guard let kind = $0.kind else { return false }
            return kind == .relay || kind == .cloudflare
        }
        let directReachable = reachable(directLines)
        let fallbackReachable = directReachable.isEmpty ? reachable(fallbackLines) : []
        let candidates = directReachable.isEmpty ? fallbackReachable : directReachable

        guard let best = candidates.first else {
            bestAutoProbe = .failed("无可达线路")
            currentLineProbe = .failed("当前线路不可用")
            return
        }
        bestAutoProbe = .ok(best.ms)
        recordLatency(best.ms)

        let currentURL = profile.resolvedBaseURL?.absoluteString
        var currentMS: Int?
        if let currentURL, case .ok(let ms) = probes[currentURL] { currentMS = ms }
        // 25ms 防抖只在同类最优池内生效；当前若在中转/Cloudflare 而直连已恢复，必须切回直连。
        let hysteresis = 25
        let currentIsInBestPool = candidates.contains { $0.line.urlString == currentURL }
        if currentURL == best.line.urlString
            || (currentIsInBestPool && currentMS.map { $0 - best.ms <= hysteresis } == true) {
            if let currentMS { currentLineProbe = .ok(currentMS) }
            return
        }

        guard registry.setLineMode(profileID: profile.id, mode: .automatic) != nil,
              let updated = registry.selectLine(profileID: profile.id, urlString: best.line.urlString) else { return }
        await load(profile: updated)
        guard !Task.isCancelled else { return }
        currentLineProbe = .ok(best.ms)
        autoSelectionNotice = "已自动切换到 \(best.line.label) · \(best.ms) ms"
    }

    nonisolated fileprivate static func shortProbeFailure(_ error: AIHubDirectError) -> String {
        switch error {
        case .invalidBaseURL:
            return "地址无效"
        case .network(let message):
            if message.contains("超时") || message.contains("拒绝") { return "连接超时" }
            if message.contains("本地网络") { return "本地网络受限" }
            return "离线"
        case .http(let status, _, _, _):
            return "HTTP \(status)"
        default:
            return "探测失败"
        }
    }

    /// 连接成功后拉取电脑最新地址快照并替换候选；失败静默保留旧候选，不阻塞会话加载。
    func refreshConnectionInfo(profile: ConnectionProfile, registry: ConnectionRegistry) async -> ConnectionProfile {
        guard status == .online, let client else { return profile }
        do {
            let reply = try await client.getConnectionInfo()
            guard !Task.isCancelled else { return profile }
            let info = RemoteConnectionInfo.parse(reply)
            return registry.replaceCandidateLines(profileID: profile.id, lines: info.candidateLines()) ?? profile
        } catch {
            return profile
        }
    }

    func load(profile: ConnectionProfile) async {
        guard !isLoading else { return }
        let token = UUID()
        let priorWasOnline = status == .online
        loadToken = token
        isLoading = true
        sessionActivePrompt = nil
        errorMessage = nil
        needsRepair = false
        archivedActionError = nil
        archivedActionSuccess = nil
        autoSelectionNotice = nil
        isAutoSelecting = false
        autoSelectGeneration = UUID()
        defer {
            if loadToken == token { isLoading = false }
        }

        guard let baseURL = profile.resolvedBaseURL else {
            applyLocalCredentialFailure(message: "远程电脑地址无效，请重新配对。")
            return
        }
        guard let credentials = AIHubPairedCredentials.load(profileID: profile.id.uuidString) else {
            applyLocalCredentialFailure(message: nil)
            return
        }

        let client = AIHubDirectClient(baseURL: baseURL, credentials: credentials)
        self.client = client
        grantedPermissions = Self.permissionSet(from: credentials.permissions)
        status = .connecting
        _ = await enqueueRefresh(profile: profile,
                                 validity: .load(token),
                                 fresh: false,
                                 mode: .load(priorWasOnline: priorWasOnline))
    }

    private func applyLocalCredentialFailure(message: String?) {
        client = nil
        sessions = []
        workspaceItems = []
        workspaceGroups = []
        combinedWorkspaceGroups = []
        workspaceGroupingNotice = nil
        archivedSessions = []
        archivedGroupingNotice = nil
        isRestoringSessionID = nil
        grantedPermissions = nil
        status = .unpaired
        needsRepair = true
        errorMessage = message
    }

    internal func applyUnrepairableCredentialFailure(_ error: AIHubDirectError) {
        client = nil
        sessions = []
        workspaceItems = []
        workspaceGroups = []
        combinedWorkspaceGroups = []
        workspaceGroupingNotice = nil
        archivedSessions = []
        archivedGroupingNotice = nil
        isRestoringSessionID = nil
        grantedPermissions = nil
        sessionActivePrompt = nil
        status = .unpaired
        needsRepair = true
        errorMessage = error.localizedDescription
    }

    private func isRefreshValid(_ validity: RefreshValidity) -> Bool {
        switch validity {
        case .load(let token):
            return loadToken == token
        case .write(let generation):
            return sessionGeneration == generation
        }
    }

    /// 串行 single-flight 队列：后到的刷新排在已有刷新之后执行，既不丢请求也不互相吞；
    /// 写后刷新在调用时（即写成功后）入队，保证其数据一定在写成功之后才读取。
    internal func enqueueRefresh(profile: ConnectionProfile,
                                validity: RefreshValidity,
                                fresh: Bool,
                                mode: RemoteRefreshMode) async -> RemoteRefreshOutcome {
        let previous = refreshTail
        let id = UUID()
        let task = Task<RemoteRefreshOutcome, Never> { @MainActor [weak self] in
            if let previous {
                _ = await previous.task.value
            }
            guard let self else { return .stale }
            guard self.isRefreshValid(validity), !Task.isCancelled else { return .stale }
            return await self.runRefreshPass(profile: profile, fresh: fresh, mode: mode, validity: validity)
        }
        refreshTail = (id: id, task: task)
        let outcome = await task.value
        if let tail = refreshTail, tail.id == id { refreshTail = nil }
        return outcome
    }

    /// 一次权威重读：活跃会话、工作区清单、归档会话（fresh 时三者都带 fresh=1）。
    /// 不设置 `.connecting`，写后刷新不会闪回连接中；失败时按类别保留/更新状态。
    private func runRefreshPass(profile: ConnectionProfile,
                                fresh: Bool,
                                mode: RemoteRefreshMode,
                                validity: RefreshValidity) async -> RemoteRefreshOutcome {
        guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
        guard let client = self.client else {
            let message = "尚未连接电脑。"
            switch mode {
            case .writeRefresh:
                break
            case .load(_):
                status = .offline
                errorMessage = "读取远程会话失败：\(message)"
            }
            return .failed(message)
        }

        do {
            let sessionsReply = try await client.listSessions(fresh: fresh)
            guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
            let rows = try RemoteSessionRow.rows(from: sessionsReply)
            guard isRefreshValid(validity), !Task.isCancelled else { return .stale }

            var workspacesReply: JSONObject?
            var workspaceFailure: String?
            do {
                workspacesReply = try await client.listWorkspaces(fresh: fresh)
            } catch let error as AIHubDirectError {
                if error.requiresRepair { throw error }
                guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
                if case .permissionDenied(let required, let granted, let message) = error {
                    if let granted { grantedPermissions = Set(granted) }
                    workspaceFailure = Self.permissionDeniedText(required: required, message: message)
                } else {
                    workspaceFailure = "工作区列表暂不可用，已按「未分组」显示会话。"
                }
            } catch {
                guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
                workspaceFailure = "工作区列表暂不可用，已按「未分组」显示会话。"
            }
            guard isRefreshValid(validity), !Task.isCancelled else { return .stale }

            var archivedRows: [RemoteSessionRow] = []
            var archivedFailure: String?
            do {
                let archivedReply = try await client.listSessions(archived: true, fresh: fresh)
                guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
                let parsed = try RemoteSessionRow.rows(from: archivedReply)
                let activeIDs = Set(rows.map(\.id))
                archivedRows = parsed.filter { !activeIDs.contains($0.id) }
            } catch let error as AIHubDirectError {
                if error.requiresRepair { throw error }
                guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
                if case .permissionDenied(let required, _, let message) = error {
                    archivedFailure = "归档列表暂不可用：\(Self.permissionDeniedText(required: required, message: message))"
                } else {
                    archivedFailure = "归档列表暂不可用，请稍后重试。"
                }
            } catch {
                guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
                archivedFailure = "归档列表暂不可用，请稍后重试。"
            }
            guard isRefreshValid(validity), !Task.isCancelled else { return .stale }

            let grouping = RemoteWorkspaceGroup.groups(sessions: rows, workspaceReply: workspacesReply)
            let parsedItems = workspacesReply.flatMap { RemoteWorkspaceItem.items(from: $0) } ?? []
            let combined = RemoteWorkspaceGroup.groups(sessions: rows + archivedRows, workspaceReply: workspacesReply)
            guard isRefreshValid(validity), !Task.isCancelled else { return .stale }

            sessions = rows
            workspaceItems = parsedItems
            workspaceGroups = grouping.groups
            if let workspaceFailure {
                workspaceGroupingNotice = workspaceFailure
            } else if grouping.degraded {
                workspaceGroupingNotice = "工作区列表暂不可用，已按「未分组」显示会话。"
            } else {
                workspaceGroupingNotice = nil
            }
            archivedSessions = archivedRows
            archivedGroupingNotice = archivedFailure
            combinedWorkspaceGroups = combined.groups
            status = .online
            errorMessage = nil
            needsRepair = false

            if let workspaceFailure {
                return .partial(workspaceFailure)
            }
            if grouping.degraded {
                return .partial("工作区列表暂不可用，已按「未分组」显示会话。")
            }
            if let archivedFailure {
                return .partial(archivedFailure)
            }
            return .success
        } catch let hub as AIHubDirectError {
            guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
            if hub.requiresRepair {
                applyUnrepairableCredentialFailure(hub)
                return .needsRepair
            }
            if case .permissionDenied(let required, let granted, let message) = hub {
                if let granted { grantedPermissions = Set(granted) }
                let friendly = Self.permissionDeniedText(required: required, message: message)
                needsRepair = false
                switch mode {
                case .writeRefresh:
                    // 保留 online 与现有列表/错误文案，只把权限不足作为刷新失败提示返回。
                    break
                case .load(let priorWasOnline):
                    status = priorWasOnline ? .online : .offline
                    errorMessage = friendly
                    archivedActionSuccess = nil
                    archivedActionError = friendly
                }
                return .permissionDenied(friendly)
            }
            let friendly = Self.refreshFailureText(hub)
            switch mode {
            case .writeRefresh:
                break
            case .load(_):
                status = .offline
                errorMessage = hub.localizedDescription
            }
            return .failed(friendly)
        } catch {
            guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
            let friendly = "刷新远程会话失败：\(error.localizedDescription)"
            switch mode {
            case .writeRefresh:
                break
            case .load(_):
                status = .offline
                errorMessage = friendly
            }
            return .failed(friendly)
        }
    }

}
