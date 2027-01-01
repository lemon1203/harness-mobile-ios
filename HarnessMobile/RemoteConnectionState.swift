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
    /// build 135：归档是次要数据——瞬时失败保留上次成功列表、不弹全宽警告，静默补取一次（只重取 archived）。
    /// 非发布：补偿任务/令牌/在途标记；新权威刷新或重新配对即作废；权限不足不自动重试。
    private var archivedRetryTask: Task<Void, Never>?
    private var archivedRetryToken = UUID()
    private var archivedRetryInFlight = false
    /// 最近一次权威刷新用的工作区回复：archived 补偿成功后按同一口径重建 `combinedWorkspaceGroups`。
    private var archivedRetryWorkspaceReply: JSONObject?
    /// 补偿沿用触发那一轮的 fresh 语义（写后刷新 fresh=1 的失败补偿也 fresh=1；用户显式重试恒 fresh=1）。
    private var archivedRetryFresh = false
    /// 归档补偿/用户重试在途：仅驱动「已归档」区域的重试进行态（主列表无感）。
    @Published private(set) var isRetryingArchived = false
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
    /// build 135：聊天页实时上报的「正在生成」会话（live 运行覆盖）。根页行运行环 = 列表快照 `row.running` || 此集合；
    /// 离开会话时若仍在生成则保留（远程还在跑），由 `state.load` 权威列表校正/清理 stale 项；
    /// 重新配对/凭据失效时清空。
    @Published internal(set) var liveRunningSessionIDs: Set<String> = []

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

    // MARK: - live 运行覆盖（build 135：根页运行环实时同步）

    /// 聊天页上报真实生成态：仅值变化时发布，避免状态刷新时无谓触发整页重算。
    func setLiveRunning(_ running: Bool, sessionID: String) {
        guard !sessionID.isEmpty else { return }
        if running {
            if !liveRunningSessionIDs.contains(sessionID) { liveRunningSessionIDs.insert(sessionID) }
        } else if liveRunningSessionIDs.contains(sessionID) {
            liveRunningSessionIDs.remove(sessionID)
        }
    }

    /// 根页行合并运行态：列表快照 running（state.load 权威）或聊天页实时上报。
    func isLiveRunning(_ sessionID: String) -> Bool {
        liveRunningSessionIDs.contains(sessionID)
    }

    /// 权威列表刷新后校准 live 覆盖：只保留权威 running=true 的会话（已结束/归档/删除的 stale 项清掉）。
    private func reconcileLiveRunningAfterAuthoritativeLoad(_ rows: [RemoteSessionRow]) {
        guard !liveRunningSessionIDs.isEmpty else { return }
        let runningIDs = Set(rows.filter(\.running).map(\.id))
        let next = liveRunningSessionIDs.intersection(runningIDs)
        if next != liveRunningSessionIDs { liveRunningSessionIDs = next }
    }

    /// 根页重新可见（从会话返回/抽屉打开）时的轻量刷新：不切 `.connecting`、不覆盖现有错误提示，
    /// 只经串行队列重读权威列表以校准 running（含 live 覆盖清理）；失败保留现状，下次显式刷新再试。
    func refreshListQuietly(profile: ConnectionProfile) async {
        guard !isLoading, status == .online, !needsRepair, !isAutoSelecting, client != nil else { return }
        _ = await enqueueRefresh(profile: profile,
                                 validity: .write(sessionGeneration),
                                 fresh: false,
                                 mode: .writeRefresh)
    }

    // MARK: - 归档列表瞬时失败恢复（build 135：次要数据不清空、不弹全宽警告、静默补取一次）

    /// 归档列表瞬时失败（非权限不足）的固定原因；仅在「已归档」筛选且确实无可用归档数据时展示。
    private static let archivedTransientFailureText = "归档列表暂不可用，请稍后重试。"

    /// 作废尚未执行/在途的归档补偿（新一轮权威刷新、重新配对、凭据失效时调用）。
    private func cancelArchivedRetry() {
        archivedRetryTask?.cancel()
        archivedRetryTask = nil
        archivedRetryToken = UUID()
        archivedRetryInFlight = false
        isRetryingArchived = false
    }

    /// 瞬时失败后只补取一次 archived（600ms 后、只重取归档、不动主列表/工作区降级提示/动作错误）。
    private func scheduleArchivedRetryIfNeeded(fresh: Bool) {
        archivedRetryTask?.cancel()
        archivedRetryTask = nil
        archivedRetryToken = UUID()
        archivedRetryFresh = fresh
        guard status == .online, !needsRepair, client != nil else { return }
        let token = archivedRetryToken
        archivedRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            await self.performArchivedRetry(token: token)
        }
    }

    /// 用户显式重试归档列表（归档区域「重试」）：仅重取 archived（fresh=1），不切 `.connecting`、不动主列表。
    func retryArchivedList() async {
        guard !isLoading, status == .online, !needsRepair, client != nil, !archivedRetryInFlight else { return }
        archivedRetryTask?.cancel()
        archivedRetryTask = nil
        archivedRetryToken = UUID()
        archivedRetryFresh = true
        await performArchivedRetry(token: archivedRetryToken)
    }

    /// 只重取 archived 并更新归档列表/合并分组：成功清原因；失败保留上次成功归档（确实无数据时才留原因给归档区域）。
    private func performArchivedRetry(token: UUID) async {
        guard archivedRetryToken == token, !archivedRetryInFlight, !isLoading, !needsRepair,
              status == .online, let client = self.client else { return }
        archivedRetryInFlight = true
        isRetryingArchived = true
        defer {
            if archivedRetryToken == token {
                archivedRetryInFlight = false
                archivedRetryTask = nil
                isRetryingArchived = false
            }
        }
        let generation = sessionGeneration
        do {
            let reply = try await client.listSessions(archived: true, fresh: archivedRetryFresh)
            guard archivedRetryToken == token, sessionGeneration == generation, !Task.isCancelled else { return }
            let parsed = try RemoteSessionRow.rows(from: reply)
            let activeIDs = Set(sessions.map(\.id))
            let archivedRows = parsed.filter { !activeIDs.contains($0.id) }
            archivedSessions = archivedRows
            archivedGroupingNotice = nil
            combinedWorkspaceGroups = RemoteWorkspaceGroup.groups(sessions: sessions + archivedRows,
                                                                 workspaceReply: archivedRetryWorkspaceReply).groups
        } catch let hub as AIHubDirectError {
            guard archivedRetryToken == token, sessionGeneration == generation, !Task.isCancelled else { return }
            if hub.requiresRepair {
                applyUnrepairableCredentialFailure(hub)
                return
            }
            if case .permissionDenied(let required, let granted, let message) = hub {
                if let granted { grantedPermissions = Set(granted) }
                archivedSessions = []
                archivedGroupingNotice = "归档列表暂不可用：\(Self.permissionDeniedText(required: required, message: message))"
                // 权限降级时同步重建合并分组：否则旧归档行仍留在 combinedWorkspaceGroups 里，
                // 而 archivedIDs 已空，会被根页当作活跃会话显示，直到下一次权威刷新。
                combinedWorkspaceGroups = RemoteWorkspaceGroup.groups(sessions: sessions,
                                                                     workspaceReply: archivedRetryWorkspaceReply).groups
                return
            }
            if archivedSessions.isEmpty { archivedGroupingNotice = Self.archivedTransientFailureText }
        } catch {
            guard archivedRetryToken == token, sessionGeneration == generation, !Task.isCancelled else { return }
            // 只补这一次：仍失败时保留上次成功归档；确实无可用归档数据才把原因留给「已归档」区域展示。
            if archivedSessions.isEmpty { archivedGroupingNotice = Self.archivedTransientFailureText }
        }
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
        liveRunningSessionIDs = []
        cancelArchivedRetry()
        archivedRetryWorkspaceReply = nil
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

    /// 当前线路延迟展示（只读探测，不影响 E2EE 状态）；失败仅更新探测状态，不覆盖会话错误。
    func probeCurrentLine(profile: ConnectionProfile) async {
        guard let url = profile.resolvedBaseURL else {
            currentLineProbe = .failed("地址无效")
            return
        }
        let token = loadToken
        currentLineProbe = .measuring
        let instanceId = profile.instanceId ?? AIHubPairedCredentials.load(profileID: profile.id.uuidString)?.instanceId
        switch await AIHubDirectClient.probeHealth(baseURL: url, instanceId: instanceId) {
        case .success(let ms):
            // 探测期间若已切线/重连（loadToken 轮换），丢弃过期结果，避免写错当前线路延迟。
            guard loadToken == token else { return }
            currentLineProbe = .ok(ms)
            recordLatency(ms)
        case .failure(let error):
            guard loadToken == token else { return }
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
        // 探测期间用户可能手动固定线路：以 registry 最新 lineMode 为准，绝不覆盖手动选择。
        guard autoSelectGeneration == token, !Task.isCancelled,
              registry.profiles.first(where: { $0.id == profile.id })?.lineMode == .automatic else { return }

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
        liveRunningSessionIDs = []
        cancelArchivedRetry()
        archivedRetryWorkspaceReply = nil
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
        liveRunningSessionIDs = []
        cancelArchivedRetry()
        archivedRetryWorkspaceReply = nil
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
        // 新一轮权威刷新接管归档：作废上一轮尚未执行/在途的 archived 补偿，避免与本次结果竞态。
        cancelArchivedRetry()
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
            var archivedPermissionDenied = false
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
                    archivedPermissionDenied = true
                } else {
                    // 瞬时失败（网络/5xx/解析）：次要数据，不改主列表；由下方保留旧归档 + 静默补取一次。
                    archivedFailure = Self.archivedTransientFailureText
                }
            } catch {
                guard isRefreshValid(validity), !Task.isCancelled else { return .stale }
                archivedFailure = Self.archivedTransientFailureText
            }
            guard isRefreshValid(validity), !Task.isCancelled else { return .stale }

            // 归档是次要数据（build 135）：瞬时失败保留上次成功列表、不弹全宽警告，合并分组按保留数据重建；
            // 权限不足沿用既有明示口径（清空归档并给出原因，但只在「已归档」筛选区域展示，不影响主列表）。
            let archivedDisplayRows: [RemoteSessionRow]
            let archivedDisplayNotice: String?
            if let archivedFailure {
                if archivedPermissionDenied {
                    archivedDisplayRows = []
                    archivedDisplayNotice = archivedFailure
                } else {
                    archivedDisplayRows = archivedSessions
                    // 有上次成功数据就不提示（保留数据继续展示）；确实无数据才留原因给「已归档」区域。
                    archivedDisplayNotice = archivedSessions.isEmpty ? archivedFailure : nil
                }
            } else {
                archivedDisplayRows = archivedRows
                archivedDisplayNotice = nil
            }

            let grouping = RemoteWorkspaceGroup.groups(sessions: rows, workspaceReply: workspacesReply)
            let parsedItems = workspacesReply.flatMap { RemoteWorkspaceItem.items(from: $0) } ?? []
            let combined = RemoteWorkspaceGroup.groups(sessions: rows + archivedDisplayRows, workspaceReply: workspacesReply)
            guard isRefreshValid(validity), !Task.isCancelled else { return .stale }

            sessions = rows
            // 权威列表（running 为电脑端真实状态）校准 live 覆盖：清理已结束/归档/删除会话的 stale 运行环。
            reconcileLiveRunningAfterAuthoritativeLoad(rows)
            workspaceItems = parsedItems
            workspaceGroups = grouping.groups
            if let workspaceFailure {
                workspaceGroupingNotice = workspaceFailure
            } else if grouping.degraded {
                workspaceGroupingNotice = "工作区列表暂不可用，已按「未分组」显示会话。"
            } else {
                workspaceGroupingNotice = nil
            }
            archivedSessions = archivedDisplayRows
            archivedGroupingNotice = archivedDisplayNotice
            combinedWorkspaceGroups = combined.groups
            archivedRetryWorkspaceReply = workspacesReply
            status = .online
            errorMessage = nil
            needsRepair = false
            // 归档瞬时失败：只补取 archived 一次（沿用本轮 fresh 语义）；权限不足/成功则作废旧的待触发补偿。
            if archivedFailure != nil, !archivedPermissionDenied {
                scheduleArchivedRetryIfNeeded(fresh: fresh)
            } else {
                cancelArchivedRetry()
            }

            if let workspaceFailure {
                return .partial(workspaceFailure)
            }
            if grouping.degraded {
                return .partial("工作区列表暂不可用，已按「未分组」显示会话。")
            }
            // 仅权限不足沿用 partial 明示（写后刷新会带出原因）；瞬时失败由静默补偿/「已归档」区域承接，不打扰主列表。
            if archivedPermissionDenied, let archivedFailure {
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
