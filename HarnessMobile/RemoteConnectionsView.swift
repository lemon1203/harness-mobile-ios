import SwiftUI
import UIKit

/// 一台远程电脑的本地连接档案。旧档案只有 id/name/host/port；配对后追加 baseURL/instanceId/pairedAt。
/// 这里只保存非敏感连接信息；设备密钥、设备凭据与 ticket 绝不写入 UserDefaults。
struct ConnectionProfile: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var host: String
    var port: Int
    var baseURLString: String?
    var instanceId: String?
    var pairedAt: Double?

    init(id: UUID = UUID(),
         name: String,
         host: String,
         port: Int,
         baseURLString: String? = nil,
         instanceId: String? = nil,
         pairedAt: Double? = nil) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.baseURLString = baseURLString
        self.instanceId = instanceId
        self.pairedAt = pairedAt
    }

    /// 配对档案优先使用保存的完整基址（可含部署前缀）；旧档案回退 http://host:port。
    var resolvedBaseURL: URL? {
        if let baseURLString, let url = AIHubDirectAddress.normalizedBaseURL(from: baseURLString) {
            return url
        }
        let rawHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawHost.isEmpty else { return nil }
        let shownHost = rawHost.contains(":") && !rawHost.hasPrefix("[") ? "[\(rawHost)]" : rawHost
        return AIHubDirectAddress.normalizedBaseURL(from: "http://\(shownHost):\(port)")
    }

    var displayAddress: String {
        if let url = resolvedBaseURL { return AIHubDirectAddress.hostPortDisplay(for: url) }
        return host.isEmpty ? "地址无效" : "\(host):\(port)"
    }
}

enum RemoteConnectionStatus: Equatable {
    case unpaired
    case disconnected
    case connecting
    case online
    case offline

    var title: String {
        switch self {
        case .unpaired: return "未配对"
        case .disconnected: return "未连接"
        case .connecting: return "连接中"
        case .online: return "在线"
        case .offline: return "离线"
        }
    }

    var tint: Color {
        switch self {
        case .unpaired, .disconnected: return HMColor.textSecondary
        case .connecting: return HMColor.warning
        case .online: return HMColor.success
        case .offline: return HMColor.danger
        }
    }
}

/// 远程会话列表行（只读）。子代理/带 parentSessionId 的行在解析时已过滤。
struct RemoteSessionRow: Identifiable, Equatable {
    let id: String
    let title: String
    let running: Bool
    let updatedAt: Double?
    let preview: String?

    static func rows(from response: JSONObject) throws -> [RemoteSessionRow] {
        guard let items = response["items"] as? [JSONObject] else {
            throw AIHubDirectError.invalidResponse
        }
        var rows: [RemoteSessionRow] = []
        for item in items {
            guard let sessionId = item["sessionId"] as? String, !sessionId.isEmpty else { continue }
            if let origin = item["origin"] as? String, origin == "subagent" { continue }
            if item["parentSessionId"] is String { continue }

            let rawTitle = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isBlank = (item["blank"] as? Bool) ?? false
            // 只读历史入口不展示电脑端建了但未发消息的空会话；仅前端展示过滤，不改服务端数据。
            if isBlank { continue }
            let title: String
            if !rawTitle.isEmpty {
                title = rawTitle
            } else {
                title = "未命名会话"
            }
            let running = (item["running"] as? Bool) ?? false
            let updatedAt: Double?
            if let value = (item["updatedAt"] as? NSNumber)?.doubleValue, value > 0 {
                updatedAt = value
            } else {
                updatedAt = nil
            }
            var preview: String?
            if let lastMessage = item["lastMessage"] as? JSONObject,
               let rawText = lastMessage["text"] as? String {
                let collapsed = rawText.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                preview = collapsed.isEmpty ? nil : collapsed
            }
            rows.append(RemoteSessionRow(id: sessionId,
                                         title: title,
                                         running: running,
                                         updatedAt: updatedAt,
                                         preview: preview))
        }
        return rows
    }
}

/// 远程侧栏的工作区分组；仅含至少一条可见会话的工作区，未归属会话归入末尾 `__ungrouped__`。
struct RemoteWorkspaceGroup: Identifiable, Equatable {
    static let ungroupedID = "__ungrouped__"

    let id: String
    let title: String
    let path: String
    let sessions: [RemoteSessionRow]

    var isUngrouped: Bool { id == Self.ungroupedID }

    /// 按工作区返回顺序分组，保持 sessions 原始顺序；同一会话只归属第一个命中的工作区。
    /// workspaces 响应缺失/形状无效时降级为末尾单个「未分组」，不影响已成功取得的 sessions。
    static func groups(sessions: [RemoteSessionRow],
                       workspaceReply: JSONObject?) -> (groups: [RemoteWorkspaceGroup], degraded: Bool) {
        var uniqueSessions: [RemoteSessionRow] = []
        var seenSessionIDs = Set<String>()
        for row in sessions where seenSessionIDs.insert(row.id).inserted {
            uniqueSessions.append(row)
        }
        guard !uniqueSessions.isEmpty else { return ([], false) }

        guard let workspaceReply,
              let workspaceItems = workspaceReply["items"] as? [JSONObject] else {
            return ([ungrouped(uniqueSessions)], true)
        }

        var groups: [RemoteWorkspaceGroup] = []
        var assigned = Set<String>()
        var seenWorkspaceIDs = Set<String>()
        var degraded = false
        for item in workspaceItems {
            guard let workspaceID = item["workspaceId"] as? String, !workspaceID.isEmpty else {
                degraded = true
                continue
            }
            guard seenWorkspaceIDs.insert(workspaceID).inserted else { continue }
            let path = (item["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawTitle = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = rawTitle.isEmpty ? fallbackWorkspaceTitle(path) : rawTitle
            let memberIDs = Set((item["sessionIds"] as? [String]) ?? [])
            var members: [RemoteSessionRow] = []
            for row in uniqueSessions where !assigned.contains(row.id) && memberIDs.contains(row.id) {
                assigned.insert(row.id)
                members.append(row)
            }
            if !members.isEmpty {
                groups.append(RemoteWorkspaceGroup(id: workspaceID,
                                                   title: title,
                                                   path: path,
                                                   sessions: members))
            }
        }

        let unassigned = uniqueSessions.filter { !assigned.contains($0.id) }
        if !unassigned.isEmpty {
            groups.append(ungrouped(unassigned))
        }
        return (groups, degraded)
    }

    private static func ungrouped(_ sessions: [RemoteSessionRow]) -> RemoteWorkspaceGroup {
        RemoteWorkspaceGroup(id: ungroupedID, title: "未分组", path: "", sessions: sessions)
    }

    private static func fallbackWorkspaceTitle(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        if let last = parts.last, !last.isEmpty { return String(last) }
        return "未命名工作区"
    }
}

/// 每个远程档案独立的前端状态：连接状态、只读会话列表与最近一次错误。不含任何密钥/token。
@MainActor
final class RemoteConnectionState: ObservableObject {
    @Published private(set) var status: RemoteConnectionStatus
    @Published private(set) var sessions: [RemoteSessionRow] = []
    @Published private(set) var workspaceGroups: [RemoteWorkspaceGroup] = []
    /// workspaces 拉取/解析失败时，会话仍照常展示为「未分组」；此处保留可读的降级说明。
    @Published private(set) var workspaceGroupingNotice: String?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var needsRepair = false
    /// 已归档会话（只读列表 + 恢复入口）；归档请求失败只降级提示，不阻塞活跃列表。
    @Published private(set) var archivedSessions: [RemoteSessionRow] = []
    @Published private(set) var archivedGroupingNotice: String?
    @Published private(set) var isRestoringSessionID: String?
    @Published private(set) var archivedActionError: String?
    @Published private(set) var archivedActionSuccess: String?

    private var client: AIHubDirectClient?
    private var loadToken = UUID()

    init(hasCredential: Bool) {
        self.status = hasCredential ? .disconnected : .unpaired
    }

    func markPaired() {
        loadToken = UUID()
        client = nil
        isLoading = false
        sessions = []
        workspaceGroups = []
        workspaceGroupingNotice = nil
        archivedSessions = []
        archivedGroupingNotice = nil
        isRestoringSessionID = nil
        archivedActionError = nil
        archivedActionSuccess = nil
        errorMessage = nil
        needsRepair = false
        status = .disconnected
    }

    /// 离开详情页时释放客户端引用；无持久连接，但保留上次 `.online` 与列表作为“上次在线”展示，下次进入重新读取。
    func disconnect() {
        loadToken = UUID()
        client = nil
        isLoading = false
        isRestoringSessionID = nil
        archivedActionError = nil
        archivedActionSuccess = nil
        if status == .connecting { status = .disconnected }
    }

    func load(profile: ConnectionProfile) async {
        guard !isLoading else { return }
        let token = UUID()
        loadToken = token
        isLoading = true
        errorMessage = nil
        needsRepair = false
        archivedActionError = nil
        archivedActionSuccess = nil
        defer {
            if loadToken == token { isLoading = false }
        }

        guard let baseURL = profile.resolvedBaseURL else {
            client = nil
            sessions = []
            workspaceGroups = []
            workspaceGroupingNotice = nil
            archivedSessions = []
            archivedGroupingNotice = nil
            isRestoringSessionID = nil
            status = .unpaired
            needsRepair = true
            errorMessage = "远程电脑地址无效，请重新配对。"
            return
        }
        guard let credentials = AIHubPairedCredentials.load(profileID: profile.id.uuidString) else {
            client = nil
            sessions = []
            workspaceGroups = []
            workspaceGroupingNotice = nil
            archivedSessions = []
            archivedGroupingNotice = nil
            isRestoringSessionID = nil
            status = .unpaired
            needsRepair = true
            errorMessage = nil
            return
        }

        let client = AIHubDirectClient(baseURL: baseURL, credentials: credentials)
        self.client = client
        status = .connecting
        do {
            let sessionsReply = try await client.listSessions()
            guard loadToken == token, !Task.isCancelled else { return }
            let workspacesReply: JSONObject?
            do {
                workspacesReply = try await client.listWorkspaces()
            } catch {
                // 工作区接口失败只降级为未分组，不影响已成功取得的会话列表。
                workspacesReply = nil
            }
            guard loadToken == token, !Task.isCancelled else { return }
            let rows = try RemoteSessionRow.rows(from: sessionsReply)
            let grouping = RemoteWorkspaceGroup.groups(sessions: rows, workspaceReply: workspacesReply)
            guard loadToken == token, !Task.isCancelled else { return }
            sessions = rows
            workspaceGroups = grouping.groups
            workspaceGroupingNotice = grouping.degraded ? "工作区列表暂不可用，已按「未分组」显示会话。" : nil
            status = .online
            errorMessage = nil
            needsRepair = false
            await loadArchivedSessions(client: client, token: token, activeIDs: Set(rows.map(\.id)))
        } catch let error as AIHubDirectError {
            guard loadToken == token, !Task.isCancelled else { return }
            self.client = nil
            switch error {
            case .unauthorized, .invalidCredentials, .invalidBaseURL:
                sessions = []
                workspaceGroups = []
                workspaceGroupingNotice = nil
                archivedSessions = []
                archivedGroupingNotice = nil
                isRestoringSessionID = nil
                status = .unpaired
                needsRepair = true
                errorMessage = error.localizedDescription
            case .network:
                status = .offline
                errorMessage = error.localizedDescription
            default:
                status = .offline
                errorMessage = error.localizedDescription
            }
        } catch {
            guard loadToken == token, !Task.isCancelled else { return }
            self.client = nil
            status = .offline
            errorMessage = "读取远程会话失败：\(error.localizedDescription)"
        }
    }

    /// 归档列表是只读增强：失败不影响活跃会话；过滤口径与活跃列表一致（subagent/parent/blank 跳过）。
    private func loadArchivedSessions(client: AIHubDirectClient, token: UUID, activeIDs: Set<String>) async {
        do {
            let reply = try await client.listSessions(archived: true)
            guard loadToken == token, !Task.isCancelled else { return }
            let rows = try RemoteSessionRow.rows(from: reply)
            archivedSessions = rows.filter { !activeIDs.contains($0.id) }
            archivedGroupingNotice = nil
        } catch {
            guard loadToken == token, !Task.isCancelled else { return }
            archivedSessions = []
            archivedGroupingNotice = "归档列表暂不可用，请稍后重试。"
        }
    }

    /// 恢复单个归档会话；成功后立即移除该行并重载活跃+归档，失败给中文可操作提示。
    func restoreArchivedSession(_ row: RemoteSessionRow, profile: ConnectionProfile) async {
        guard isRestoringSessionID == nil, !isLoading, let client else { return }
        isRestoringSessionID = row.id
        archivedActionError = nil
        archivedActionSuccess = nil
        defer {
            if isRestoringSessionID == row.id { isRestoringSessionID = nil }
        }
        do {
            _ = try await client.unarchiveSession(sessionId: row.id)
            guard isRestoringSessionID == row.id, !Task.isCancelled else { return }
            archivedSessions.removeAll { $0.id == row.id }
            await load(profile: profile)
            guard isRestoringSessionID == row.id, !Task.isCancelled else { return }
            archivedActionSuccess = "已恢复「\(row.title)」，现可在会话列表中打开。"
        } catch {
            guard isRestoringSessionID == row.id, !Task.isCancelled else { return }
            archivedActionError = Self.friendlyRestoreError(error)
        }
    }

    private static func friendlyRestoreError(_ error: Error) -> String {
        guard let hubError = error as? AIHubDirectError else {
            return "恢复归档会话失败：\(error.localizedDescription)"
        }
        switch hubError {
        case .http(let status, let code, _, _):
            if status == 403 || code == "forbidden" {
                return "当前配对权限不足，无法在手机上恢复归档会话（需要电脑端完整权限 files.write）。请在电脑端取消归档，或重新以完整权限配对。"
            }
            if status == 404 || code == "session-not-found" {
                return "该会话已不存在或已被删除，无法恢复。"
            }
            if status >= 500 {
                return "电脑端暂时无法恢复该会话（HTTP \(status)），请稍后重试。"
            }
            return hubError.localizedDescription
        case .unauthorized, .invalidCredentials:
            return "设备凭据已失效，请返回远程列表重新扫码配对后再试。"
        case .network:
            return "无法连接电脑：\(hubError.localizedDescription) 请确认电脑在线后重试。"
        default:
            return "恢复归档会话失败：\(hubError.localizedDescription)"
        }
    }
}

@MainActor
final class ConnectionRegistry: ObservableObject {
    @Published private(set) var profiles: [ConnectionProfile] = []
    private var states: [UUID: RemoteConnectionState] = [:]
    private let defaultsKey = "harness-mobile.remote-profiles.v1"

    init() { load() }

    func state(for id: UUID) -> RemoteConnectionState {
        if let existing = states[id] { return existing }
        let hasCredential = AIHubPairedCredentials.load(profileID: id.uuidString) != nil
        let created = RemoteConnectionState(hasCredential: hasCredential)
        states[id] = created
        return created
    }

    /// 配对前确定目标档案 id：优先同一实例号，其次同一基址（含旧档案）；否则新 id。
    func targetProfileID(instanceId: String, baseURL: URL) -> UUID {
        let normalized = AIHubDirectAddress.normalizedBaseURL(from: baseURL.absoluteString)?.absoluteString
            ?? baseURL.absoluteString
        if let existing = profiles.first(where: { $0.instanceId == instanceId })
            ?? profiles.first(where: { $0.resolvedBaseURL?.absoluteString == normalized }) {
            return existing.id
        }
        return UUID()
    }

    @discardableResult
    func upsertPaired(profileID: UUID, name: String, baseURL: URL, instanceId: String) -> ConnectionProfile {
        let normalized = AIHubDirectAddress.normalizedBaseURL(from: baseURL.absoluteString) ?? baseURL
        let host = normalized.host ?? baseURL.host ?? ""
        let scheme = normalized.scheme?.lowercased() ?? "http"
        let port = normalized.port ?? (scheme == "https" ? 443 : 80)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? "远程电脑" : trimmedName
        let pairedAt = Date().timeIntervalSince1970

        if let index = profiles.firstIndex(where: { $0.id == profileID }) {
            profiles[index].name = displayName
            profiles[index].host = host
            profiles[index].port = port
            profiles[index].baseURLString = normalized.absoluteString
            profiles[index].instanceId = instanceId
            profiles[index].pairedAt = pairedAt
            save()
            state(for: profileID).markPaired()
            return profiles[index]
        }

        let profile = ConnectionProfile(id: profileID,
                                        name: displayName,
                                        host: host,
                                        port: port,
                                        baseURLString: normalized.absoluteString,
                                        instanceId: instanceId,
                                        pairedAt: pairedAt)
        profiles.append(profile)
        save()
        state(for: profileID).markPaired()
        return profile
    }

    /// 兼容旧调用：仅添加未配对档案，不联网。新界面只通过配对流程添加。
    func add(name: String, host: String, port: Int) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedHost.isEmpty else { return }
        profiles.append(ConnectionProfile(name: trimmedName, host: trimmedHost, port: port))
        save()
    }

    func remove(at offsets: IndexSet) {
        for profile in offsets.compactMap({ profiles.indices.contains($0) ? profiles[$0] : nil }) {
            states.removeValue(forKey: profile.id)
            AIHubPairedCredentials.delete(profileID: profile.id.uuidString)
        }
        profiles.remove(atOffsets: offsets)
        save()
    }

    func remove(profileID: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        let profile = profiles[index]
        states.removeValue(forKey: profile.id)
        AIHubPairedCredentials.delete(profileID: profile.id.uuidString)
        profiles.remove(at: index)
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([ConnectionProfile].self, from: data) else { return }
        profiles = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}

struct RemoteConnectionsView: View {
    @StateObject private var registry = ConnectionRegistry()
    @State private var showPairing = false

    var body: some View {
        NavigationStack {
            Group {
                if registry.profiles.isEmpty {
                    emptyState
                } else {
                    profileList
                }
            }
            .navigationTitle("远程")
            .navigationBarTitleDisplayMode(.large)
            .hmEnableInteractivePop()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        HMHaptics.tap()
                        showPairing = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("配对远程电脑")
                }
            }
            .sheet(isPresented: $showPairing) {
                AIHubPairingSheet(registry: registry)
            }
            .tint(HMColor.accent)
        }
    }

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 12) {
                HMStateCard(
                    icon: "desktopcomputer",
                    title: "直连远程电脑",
                    message: "扫描电脑面板上的 AI Hub 配对二维码，或粘贴配对链接，完成加密配对后即可只读查看远程会话列表。",
                    tint: HMColor.accent,
                    actionTitle: "配对远程电脑",
                    action: { showPairing = true }
                )
                HMNotice(text: "只接受局域网、VPN 或手填的 HTTP/HTTPS 直连地址；中转与 TCP 线路不在当前版本支持范围。配对成功后二维码即失效。", tone: .info, icon: "wifi")
            }
            .padding(.horizontal, HMMetrics.pagePadding)
            .padding(.top, 30)
            .padding(.bottom, 28)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
    }

    private var profileList: some View {
        List {
            Section {
                ForEach(registry.profiles) { profile in
                    NavigationLink {
                        RemoteConnectionDetailView(profile: profile,
                                                   state: registry.state(for: profile.id),
                                                   registry: registry)
                    } label: {
                        RemoteProfileRow(profile: profile, state: registry.state(for: profile.id))
                    }
                }
                .onDelete { registry.remove(at: $0) }
            } header: {
                HMSectionLabel(title: "已配对 / 已保存的电脑")
            } footer: {
                Text("设备凭据只保存在本机 Keychain；删除档案会同时删除本机保存的远程凭据，不影响本机会话。左滑可删除。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.textTertiary)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listRowBackground(HMColor.surface)
        .listRowSeparatorTint(HMColor.hairline)
    }
}

private struct RemoteProfileRow: View {
    let profile: ConnectionProfile
    @ObservedObject var state: RemoteConnectionState

    var body: some View {
        HStack(spacing: 11) {
            HMIconTile(systemName: "desktopcomputer", tint: HMColor.accent, size: 36, iconSize: 15)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                Text(profile.displayAddress)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            HMBadge(text: state.status.title, tint: state.status.tint)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(profile.name)，\(profile.displayAddress)，\(state.status.title)")
    }
}

/// 配对流程：扫码或粘贴 dshpair 数据 → 解析确认 → 加密配对 → Keychain 保存 → 更新档案。
private struct AIHubPairingSheet: View {
    @ObservedObject var registry: ConnectionRegistry
    var repairProfileID: UUID? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var inviteText = ""
    @State private var invite: AIHubPairingInvite?
    @State private var selectedCandidateID: String?
    @State private var parseError: String?
    @State private var pairingError: String?
    @State private var isPairing = false
    @State private var pairingTask: Task<Void, Never>?
    @State private var showScanner = false

    private var selectedCandidate: AIHubPairingCandidate? {
        guard let invite, let selectedCandidateID else { return nil }
        return invite.candidates.first(where: { $0.id == selectedCandidateID })
    }

    var body: some View {
        NavigationStack {
            Form {
                scannerSection
                pasteSection
                if let parseError {
                    errorSection(parseError)
                }
                if let invite {
                    inviteSummarySection(invite)
                    candidateSection(invite)
                    actionSection
                }
                if let pairingError {
                    errorSection(pairingError)
                }
            }
            .hmFormBackground()
            .navigationTitle("配对远程电脑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        HMHaptics.tap()
                        pairingTask?.cancel()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("取消配对")
                }
            }
        }
        .tint(HMColor.accent)
        .interactiveDismissDisabled(isPairing)
        .onDisappear { pairingTask?.cancel() }
        .fullScreenCover(isPresented: $showScanner) {
            AIHubQRScannerScreen { code in
                handleScanned(code)
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        return Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(HMColor.textSecondary)
            .tracking(0.4)
    }

    private func sectionFooter(_ text: String) -> some View {
        return Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(HMColor.textTertiary)
            .lineSpacing(2)
    }

    private func errorSection(_ message: String) -> some View {
        return Section {
            HMNotice(text: message, tone: .error, icon: "exclamationmark.triangle.fill")
                .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4))
                .listRowBackground(Color.clear)
        }
    }

    private var scannerSection: some View {
        return Section {
            Button {
                HMHaptics.tap()
                pairingError = nil
                showScanner = true
            } label: {
                HStack(spacing: 10) {
                    HMIconTile(systemName: "qrcode.viewfinder", tint: HMColor.accent, size: 32, iconSize: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("扫码配对")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text("扫描电脑面板上的 AI Hub 配对二维码")
                            .font(.system(size: 12))
                            .foregroundStyle(HMColor.textSecondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isPairing)
            .accessibilityLabel("扫码配对")
        } header: {
            sectionHeader("扫码配对")
        } footer: {
            sectionFooter("相机只识别 dshpair:// 配对二维码；配对成功后二维码即失效。")
        }
    }

    private var pasteSection: some View {
        return Section {
            TextField("粘贴 dshpair://v1?... 或配对二维码中的 JSON", text: $inviteText, axis: .vertical)
                .font(.system(size: 13, weight: .regular, design: .monospaced))
                .lineLimit(4...8)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(isPairing)
                .onChange(of: inviteText) { _, _ in
                    if invite != nil {
                        invite = nil
                        selectedCandidateID = nil
                        pairingError = nil
                    }
                }
                .accessibilityLabel("粘贴配对链接或 JSON")
            Button {
                parseInviteText()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "text.magnifyingglass")
                    Text("解析配对内容")
                    Spacer(minLength: 4)
                }
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(HMColor.accent)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isPairing || inviteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("解析配对内容")
        } header: {
            sectionHeader("粘贴配对链接")
        } footer: {
            sectionFooter("可粘贴电脑面板提供的 dshpair://v1?... 链接，或原始配对 JSON。配对内容只在内存中解析，不会保存原始二维码或票据。")
        }
    }

    private func infoRow(icon: String, title: String, value: String, monospaced: Bool = false) -> some View {
        return HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HMColor.textTertiary)
                .frame(width: 18)
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(HMColor.textSecondary)
            Spacer(minLength: 8)
            Text(value)
                .font(monospaced ? .system(size: 13.5, weight: .medium, design: .monospaced)
                                 : .system(size: 14.5, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
    }

    private func inviteSummarySection(_ invite: AIHubPairingInvite) -> some View {
        return Section {
            infoRow(icon: "desktopcomputer", title: "电脑名称", value: invite.name)
            infoRow(icon: "number", title: "实例号", value: invite.maskedInstanceId, monospaced: true)
            HMNotice(text: "配对成功后二维码即失效；配对内容含一次性票据，请勿截图或分享。", tone: .warning, icon: "exclamationmark.triangle.fill")
                .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4))
                .listRowBackground(Color.clear)
        } header: {
            sectionHeader("确认配对")
        } footer: {
            sectionFooter("请确认电脑名称与下面的连接地址。当前版本只支持局域网、VPN 或手填直连地址。")
        }
    }

    private func candidateSection(_ invite: AIHubPairingInvite) -> some View {
        return Section {
            ForEach(invite.candidates) { candidate in
                let selected = candidate.id == selectedCandidateID
                Button {
                    HMHaptics.select()
                    selectedCandidateID = candidate.id
                    pairingError = nil
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(selected ? HMColor.accent : HMColor.textTertiary)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(candidate.displayAddress)
                                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HMColor.textPrimary)
                                .lineLimit(1)
                            Text(candidate.label)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                            if candidate.urlString != candidate.displayAddress {
                                Text(candidate.urlString)
                                    .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                                    .foregroundStyle(HMColor.textTertiary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isPairing)
                .accessibilityLabel("\(candidate.label)，\(candidate.urlString)\(selected ? "，已选" : "")")
            }
        } header: {
            sectionHeader("连接地址（\(invite.candidates.count)）")
        } footer: {
            sectionFooter("按顺序列出局域网/手填直连、IPv6 直连与 routes 中的 HTTP 线路；公网域名或 TryCloudflare 临时隧道可能经外部隧道转发，不一定是局域网直连。已忽略 relay/public 与 TCP 路由。")
        }
    }

    private var actionSection: some View {
        return Section {
            Button {
                startPairing()
            } label: {
                HStack(spacing: 8) {
                    if isPairing {
                        ProgressView()
                            .controlSize(.small)
                            .tint(HMColor.brandOn)
                    }
                    Text(isPairing ? "正在配对…" : "配对并连接")
                        .font(.system(size: 15.5, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(HMButtonStyle(kind: .primary, height: 50, fullWidth: true))
            .disabled(isPairing || selectedCandidate == nil)
            .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4))
            .listRowBackground(Color.clear)
            .accessibilityLabel(isPairing ? "正在配对" : "配对并连接")
        } footer: {
            sectionFooter("将向选中的直连地址发送加密配对请求；成功后设备密钥与凭据只保存在本机 Keychain。取消不会保存任何凭据。")
        }
    }

    private func parseInviteText() {
        guard !isPairing else { return }
        do {
            let parsed = try AIHubPairingInvite.parse(inviteText)
            invite = parsed
            selectedCandidateID = parsed.candidates.first?.id
            parseError = nil
            pairingError = nil
            HMHaptics.success()
        } catch {
            invite = nil
            selectedCandidateID = nil
            pairingError = nil
            parseError = error.localizedDescription
            HMHaptics.error()
        }
    }

    private func handleScanned(_ code: String) {
        showScanner = false
        guard !isPairing else { return }
        do {
            let parsed = try AIHubPairingInvite.parse(code)
            invite = parsed
            selectedCandidateID = parsed.candidates.first?.id
            parseError = nil
            pairingError = nil
            HMHaptics.success()
        } catch {
            invite = nil
            selectedCandidateID = nil
            pairingError = nil
            parseError = error.localizedDescription
            HMHaptics.error()
        }
    }

    private func friendlyPairingMessage(_ error: AIHubDirectError) -> String {
        switch error {
        case .unauthorized:
            return "\(error.localizedDescription) 这张二维码为一次性，请重新出码后再试。"
        case .rateLimited:
            return error.localizedDescription
        case .network:
            return error.localizedDescription
        case .http(let status, _, _, _):
            if status >= 500 { return "电脑端配对服务暂时不可用（HTTP \(status)），请稍后重试。" }
            return error.localizedDescription
        default:
            return error.localizedDescription
        }
    }

    private func startPairing() {
        guard !isPairing, let invite, let candidate = selectedCandidate else { return }
        pairingTask?.cancel()
        HMHaptics.tap()
        isPairing = true
        pairingError = nil
        parseError = nil

        let targetID = repairProfileID ?? registry.targetProfileID(instanceId: invite.instanceId, baseURL: candidate.url)
        let profileKey = targetID.uuidString
        let previousRaw = KeychainStore.readAIHubCredential(profileID: profileKey)
        let registry = registry

        pairingTask = Task { @MainActor in
            defer { isPairing = false }
            do {
                let credentials = try await AIHubDirectClient.pair(baseURL: candidate.url,
                                                                  ticketBase64URL: invite.ticket,
                                                                  instanceId: invite.instanceId)
                guard !Task.isCancelled else { return }
                do {
                    try credentials.save(profileID: profileKey)
                } catch {
                    if let previousRaw {
                        try? KeychainStore.saveAIHubCredential(previousRaw, profileID: profileKey)
                    } else {
                        AIHubPairedCredentials.delete(profileID: profileKey)
                    }
                    guard !Task.isCancelled else { return }
                    pairingError = "配对已在电脑端成功，但保存本机凭据失败：\(error.localizedDescription)。请重新出码再配对。"
                    self.invite = nil
                    selectedCandidateID = nil
                    inviteText = ""
                    HMHaptics.error()
                    return
                }
                if Task.isCancelled {
                    if let previousRaw {
                        try? KeychainStore.saveAIHubCredential(previousRaw, profileID: profileKey)
                    } else {
                        AIHubPairedCredentials.delete(profileID: profileKey)
                    }
                    return
                }

                registry.upsertPaired(profileID: targetID,
                                      name: invite.name,
                                      baseURL: candidate.url,
                                      instanceId: invite.instanceId)
                HMHaptics.success()
                self.invite = nil
                selectedCandidateID = nil
                inviteText = ""
                dismiss()
            } catch let error as AIHubDirectError {
                guard !Task.isCancelled else { return }
                HMHaptics.error()
                pairingError = friendlyPairingMessage(error)
                if case .unauthorized = error {
                    self.invite = nil
                    selectedCandidateID = nil
                    inviteText = ""
                }
            } catch {
                guard !Task.isCancelled else { return }
                HMHaptics.error()
                pairingError = "配对失败：\(error.localizedDescription)"
            }
        }
    }
}

/// 全屏扫码界面：只负责相机预览、权限/不可用提示与关闭；识别到 dshpair:// 后回传并关闭。
private struct AIHubQRScannerScreen: View {
    let onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var cameraMessage: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            AIHubQRScannerView(onCode: { code in
                dismiss()
                onCode(code)
            }, onError: { message in
                cameraMessage = message
            })
            .ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Spacer(minLength: 0)
                    Button {
                        HMHaptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .frame(width: 44, height: 44)
                            .background(Color.black.opacity(0.46), in: Circle())
                            .contentShape(Circle())
                    }
                    .accessibilityLabel("关闭扫码")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Spacer(minLength: 0)

                if let cameraMessage {
                    VStack(spacing: 12) {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(HMColor.textSecondary)
                        Text("无法扫码")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text(cameraMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(HMColor.textSecondary)
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("关闭") {
                            HMHaptics.tap()
                            dismiss()
                        }
                        .buttonStyle(HMButtonStyle(kind: .primary, height: 44, fullWidth: false))
                        .padding(.top, 2)
                    }
                    .padding(22)
                    .frame(maxWidth: 320)
                    .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .padding(.bottom, 36)
                } else {
                    HStack(spacing: 7) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 13, weight: .semibold))
                        Text("对准电脑面板上的 AI Hub 配对二维码")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.58), in: Capsule())
                    .padding(.bottom, 36)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// 远程只读详情：读取 Keychain 凭据 → E2EE 拉取 sessions 与归档列表；仅提供归档恢复，不提供发送/模型/归档等其它写操作。
private struct RemoteConnectionDetailView: View {
    let profile: ConnectionProfile
    @ObservedObject var state: RemoteConnectionState
    @ObservedObject var registry: ConnectionRegistry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showRepair = false
    @State private var collapsedWorkspaceIDs: Set<String> = []
    @State private var searchText = ""
    @State private var selectedWorkspaceFilter: String?
    @State private var archivedCollapsed = false

    private var currentProfile: ConnectionProfile {
        registry.profiles.first(where: { $0.id == profile.id }) ?? profile
    }

    private var collapsedDefaultsKey: String {
        "harness-mobile.remote.collapsed-workspaces.\(profile.id.uuidString)"
    }

    private var isSearching: Bool {
        !normalizedQuery.isEmpty
    }

    private var normalizedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 先按搜索词过滤标题 / 预览 / 工作区名，再按工作区统计 chip 数量；不调用任何远端搜索接口。
    private var searchMatchedGroups: [RemoteWorkspaceGroup] {
        let query = normalizedQuery
        return state.workspaceGroups.map { group in
            let rows = group.sessions.filter { row in
                guard !query.isEmpty else { return true }
                if row.title.localizedCaseInsensitiveContains(query) { return true }
                if (row.preview ?? "").localizedCaseInsensitiveContains(query) { return true }
                return group.title.localizedCaseInsensitiveContains(query)
            }
            return RemoteWorkspaceGroup(id: group.id, title: group.title, path: group.path, sessions: rows)
        }
    }

    private var totalSearchMatchedCount: Int {
        return searchMatchedGroups.reduce(0) { $0 + $1.sessions.count }
    }

    private var filteredGroups: [RemoteWorkspaceGroup] {
        return searchMatchedGroups.filter { group in
            guard !group.sessions.isEmpty else { return false }
            return selectedWorkspaceFilter == nil || group.id == selectedWorkspaceFilter
        }
    }

    private func isRemoteWorkspaceCollapsed(_ id: String) -> Bool {
        if isSearching { return false }
        return collapsedWorkspaceIDs.contains(id)
    }

    var body: some View {
        ZStack {
            HMBackdrop()
            VStack(spacing: 0) {
                profileHeader
                content
            }
        }
        .navigationTitle(currentProfile.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { await state.load(profile: currentProfile) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(state.isLoading || state.status == .unpaired || state.status == .connecting)
                .accessibilityLabel(state.isLoading ? "正在刷新远程会话" : "刷新远程会话")
            }
        }
        .task(id: profile.id) {
            loadCollapsedWorkspaceIDs()
            await state.load(profile: currentProfile)
        }
        .onDisappear {
            state.disconnect()
        }
        .sheet(isPresented: $showRepair, onDismiss: {
            Task { await state.load(profile: currentProfile) }
        }) {
            AIHubPairingSheet(registry: registry, repairProfileID: currentProfile.id)
        }
    }

    private var profileHeader: some View {
        HStack(spacing: 12) {
            HMIconTile(systemName: "desktopcomputer", tint: HMColor.accent, size: 38, iconSize: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(currentProfile.name)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                Text(currentProfile.displayAddress)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            HMBadge(text: state.status.title, tint: state.status.tint)
        }
        .padding(13)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(currentProfile.name)，\(currentProfile.displayAddress)，\(state.status.title)")
    }

    @ViewBuilder
    private var content: some View {
        if state.needsRepair || state.status == .unpaired {
            repairState
        } else if state.isLoading || state.status == .connecting
                    || (state.sessions.isEmpty && state.status == .disconnected && state.errorMessage == nil) {
            loadingState
        } else if let error = state.errorMessage {
            errorState(error)
        } else if state.sessions.isEmpty {
            emptyState
        } else {
            sessionList
        }
    }

    private var repairState: some View {
        VStack(spacing: 12) {
            HMStateCard(
                icon: "qrcode.viewfinder",
                title: "需要重新配对",
                message: state.errorMessage ?? "尚未配对或凭据已失效，请重新扫码配对。",
                tint: HMColor.accent,
                actionTitle: "重新配对",
                action: { showRepair = true }
            )
            Text("也可以返回远程列表，左滑删除这台电脑的档案。")
                .font(.system(size: 12))
                .foregroundStyle(HMColor.textTertiary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .padding(.top, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
                .tint(HMColor.accent)
            Text("正在读取远程会话…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func errorState(_ message: String) -> some View {
        return VStack(spacing: 0) {
            HMStateCard(
                icon: "wifi.exclamationmark",
                title: "无法读取远程会话",
                message: message,
                tint: HMColor.warning,
                actionTitle: "重试",
                action: {
                    Task { await state.load(profile: currentProfile) }
                }
            )
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .padding(.top, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            HMStateCard(
                icon: "bubble.left.and.bubble.right",
                title: "这台电脑还没有会话",
                message: "电脑上的 AI Hub 会话出现后会显示在这里。当前版本只读展示会话列表。",
                tint: HMColor.textSecondary
            )
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .padding(.top, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var sessionList: some View {
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                HMSidebarSearchField(placeholder: "搜索远程会话", text: $searchText, dismissKeyboardOnSubmit: true)
                remoteFilterChips
                archivedActionNotice
                ForEach(filteredGroups) { group in
                    remoteWorkspaceSection(group)
                }
                if filteredGroups.isEmpty {
                    HMSidebarEmptyHint(text: isSearching ? "没有匹配的会话" : "这个工作区还没有会话")
                }
                archivedSection
                remoteFooter
            }
            .padding(.horizontal, HMMetrics.pagePadding)
            .padding(.top, 6)
            .padding(.bottom, 28)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await state.load(profile: currentProfile) }
        .onChange(of: state.workspaceGroups) { groups in
            if let filter = selectedWorkspaceFilter, !groups.contains(where: { $0.id == filter }) {
                selectedWorkspaceFilter = nil
            }
        }
    }

    private var remoteFilterChips: some View {
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                HMSidebarFilterChip(title: "全部", count: totalSearchMatchedCount, selected: selectedWorkspaceFilter == nil) {
                    HMHaptics.select()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { selectedWorkspaceFilter = nil }
                }
                ForEach(searchMatchedGroups) { group in
                    HMSidebarFilterChip(title: group.title, count: group.sessions.count, selected: selectedWorkspaceFilter == group.id) {
                        HMHaptics.select()
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { selectedWorkspaceFilter = group.id }
                    }
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
        }
    }

    private func remoteWorkspaceSection(_ group: RemoteWorkspaceGroup) -> some View {
        return remoteWorkspaceSectionContent(group, collapsed: isRemoteWorkspaceCollapsed(group.id))
    }

    private func remoteWorkspaceSectionContent(_ group: RemoteWorkspaceGroup, collapsed: Bool) -> some View {
        return VStack(alignment: .leading, spacing: 6) {
            HMSidebarWorkspaceHeader(
                title: group.title,
                count: group.sessions.count,
                collapsed: collapsed,
                iconName: group.isUngrouped ? "tray.fill" : "folder",
                accessibilityText: "\(group.title)，共 \(group.sessions.count) 个会话，\(collapsed ? "已折叠，轻点展开" : "已展开，轻点折叠")",
                onToggle: { toggleWorkspaceGroup(group.id) }
            ) {
                EmptyView()
            }
            if !collapsed {
                VStack(spacing: 2) {
                    ForEach(group.sessions) { row in
                        RemoteSessionRowView(profile: currentProfile, row: row)
                    }
                }
            }
        }
    }

    private var remoteFooter: some View {
        return VStack(alignment: .leading, spacing: 4) {
            if let notice = state.workspaceGroupingNotice {
                Text(notice)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(HMColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("点击会话可查看电脑端历史记录；已归档会话可恢复，不支持在此发送或操作。")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(HMColor.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var archivedActionNotice: some View {
        if let success = state.archivedActionSuccess {
            HMNotice(text: success, tone: .success, icon: "checkmark.circle.fill")
        } else if let error = state.archivedActionError {
            HMNotice(text: error, tone: .error, icon: "exclamationmark.triangle.fill")
        }
    }

    @ViewBuilder
    private var archivedSection: some View {
        if !state.archivedSessions.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HMSidebarWorkspaceHeader(
                    title: "已归档",
                    count: state.archivedSessions.count,
                    collapsed: archivedCollapsed,
                    iconName: "archivebox",
                    accessibilityText: "已归档，共 \(state.archivedSessions.count) 个会话，\(archivedCollapsed ? "已折叠，轻点展开" : "已展开，轻点折叠")",
                    onToggle: { toggleArchivedSection() }
                ) {
                    EmptyView()
                }
                if !archivedCollapsed {
                    VStack(spacing: 4) {
                        ForEach(state.archivedSessions) { row in
                            RemoteArchivedSessionRow(
                                row: row,
                                isRestoring: state.isRestoringSessionID == row.id,
                                onRestore: {
                                    Task { await state.restoreArchivedSession(row, profile: currentProfile) }
                                }
                            )
                        }
                    }
                }
                if let notice = state.archivedGroupingNotice {
                    Text(notice)
                        .font(.system(size: 12))
                        .foregroundStyle(HMColor.warning)
                        .padding(.horizontal, 12)
                }
            }
        } else if let notice = state.archivedGroupingNotice {
            HMNotice(text: notice, tone: .warning, icon: "exclamationmark.triangle.fill")
        }
    }

    private func toggleArchivedSection() {
        HMHaptics.select()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            archivedCollapsed.toggle()
        }
    }

    private struct RemoteArchivedSessionRow: View {
        let row: RemoteSessionRow
        let isRestoring: Bool
        let onRestore: () -> Void

        var body: some View {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    if let preview = row.preview, !preview.isEmpty {
                        Text(preview)
                            .font(.system(size: 11.5))
                            .foregroundStyle(HMColor.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if isRestoring {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(HMColor.textSecondary)
                        .frame(width: 52)
                } else {
                    Button {
                        HMHaptics.tap()
                        onRestore()
                    } label: {
                        Text("恢复")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(HMColor.accent)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(HMColor.control, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .disabled(isRestoring)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("已归档，\(row.title)\(isRestoring ? "，正在恢复" : "，轻点恢复")")
        }
    }

    private func loadCollapsedWorkspaceIDs() {
        let stored = UserDefaults.standard.stringArray(forKey: collapsedDefaultsKey) ?? []
        collapsedWorkspaceIDs = Set(stored)
    }

    private func toggleWorkspaceGroup(_ id: String) {
        HMHaptics.select()
        if collapsedWorkspaceIDs.contains(id) {
            collapsedWorkspaceIDs.remove(id)
        } else {
            collapsedWorkspaceIDs.insert(id)
        }
        if collapsedWorkspaceIDs.isEmpty {
            UserDefaults.standard.removeObject(forKey: collapsedDefaultsKey)
        } else {
            UserDefaults.standard.set(Array(collapsedWorkspaceIDs).sorted(), forKey: collapsedDefaultsKey)
        }
    }
}

private struct RemoteSessionRowView: View {
    let profile: ConnectionProfile
    let row: RemoteSessionRow

    private var updatedText: String? {
        guard let updatedAt = row.updatedAt else { return nil }
        return Self.shortTimestamp(updatedAt)
    }

    private var accessibilityText: String {
        var parts = [row.title]
        if row.running { parts.append("正在运行") }
        if let updatedText { parts.append("更新于 \(updatedText)") }
        if let preview = row.preview { parts.append(preview) }
        return parts.joined(separator: "，")
    }

    var body: some View {
        return NavigationLink {
            RemoteHistoryView(profile: profile, session: row)
                .id(row.id)
        } label: {
            HMSidebarSessionRowContent(title: row.title) {
                if row.running {
                    Circle()
                        .fill(HMColor.success)
                        .frame(width: 7, height: 7)
                } else {
                    EmptyView()
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityText)
        }
        .buttonStyle(.plain)
    }

    private static func shortTimestamp(_ raw: Double) -> String {
        let seconds = raw > 100_000_000_000 ? raw / 1000 : raw
        let date = Date(timeIntervalSince1970: seconds)
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        if calendar.isDateInToday(date) {
            formatter.dateFormat = "今天 HH:mm"
        } else if calendar.isDateInYesterday(date) {
            formatter.dateFormat = "昨天 HH:mm"
        } else if calendar.component(.year, from: date) == calendar.component(.year, from: Date()) {
            formatter.dateFormat = "M月d日 HH:mm"
        } else {
            formatter.dateFormat = "yyyy年M月d日 HH:mm"
        }
        return formatter.string(from: date)
    }
}
