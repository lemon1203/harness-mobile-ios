import Combine
import Foundation
import UIKit
import UserNotifications

// MARK: - 纯本地偏好模型（不写远程、不进日志/缓存）

enum TaskNotificationCategory: String, CaseIterable, Codable, Identifiable {
    case completion
    case failure
    case attention

    var id: String { rawValue }

    /// 通知正文只使用这三条固定文案，不带任何消息正文/预览/路径。
    var title: String {
        switch self {
        case .completion: return "已完成"
        case .failure: return "执行失败"
        case .attention: return "需要处理"
        }
    }

    var detail: String {
        switch self {
        case .completion: return "本轮正常完成"
        case .failure: return "本轮失败或被中断"
        case .attention: return "等待批准或需要你处理"
        }
    }
}

struct TaskNotificationCategoryValues: Codable, Equatable {
    var completion: Bool
    var failure: Bool
    var attention: Bool

    init(completion: Bool = true, failure: Bool = true, attention: Bool = true) {
        self.completion = completion
        self.failure = failure
        self.attention = attention
    }

    private enum CodingKeys: String, CodingKey {
        case completion
        case failure
        case attention
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        completion = try container.decodeIfPresent(Bool.self, forKey: .completion) ?? true
        failure = try container.decodeIfPresent(Bool.self, forKey: .failure) ?? true
        attention = try container.decodeIfPresent(Bool.self, forKey: .attention) ?? true
    }

    func value(for category: TaskNotificationCategory) -> Bool {
        switch category {
        case .completion: return completion
        case .failure: return failure
        case .attention: return attention
        }
    }

    mutating func set(_ value: Bool, for category: TaskNotificationCategory) {
        switch category {
        case .completion: completion = value
        case .failure: failure = value
        case .attention: attention = value
        }
    }

    subscript(category: TaskNotificationCategory) -> Bool {
        get { value(for: category) }
        set { set(newValue, for: category) }
    }
}

struct TaskNotificationOverride: Codable, Equatable {
    var completion: Bool?
    var failure: Bool?
    var attention: Bool?

    init(completion: Bool? = nil, failure: Bool? = nil, attention: Bool? = nil) {
        self.completion = completion
        self.failure = failure
        self.attention = attention
    }

    private enum CodingKeys: String, CodingKey {
        case completion
        case failure
        case attention
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        completion = try container.decodeIfPresent(Bool.self, forKey: .completion)
        failure = try container.decodeIfPresent(Bool.self, forKey: .failure)
        attention = try container.decodeIfPresent(Bool.self, forKey: .attention)
    }

    var isEmpty: Bool {
        completion == nil && failure == nil && attention == nil
    }

    func value(for category: TaskNotificationCategory) -> Bool? {
        switch category {
        case .completion: return completion
        case .failure: return failure
        case .attention: return attention
        }
    }
}

enum TaskNotificationTarget: Hashable {
    case workspace(String)
    case session(String)
}

/// 打开目标级「任务提醒」Sheet 所需的上下文。
struct TaskNotificationTargetContext: Identifiable, Equatable {
    let id = UUID()
    let scope: String
    let target: TaskNotificationTarget
    let title: String
    /// 仅会话目标使用：该会话真实归属工作区 ID（用于工作区覆盖解析；找不到为 nil）。
    let workspaceID: String?

    var targetKindLabel: String {
        switch target {
        case .workspace: return "工作区"
        case .session: return "会话"
        }
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        switch target {
        case .workspace: return "未命名工作区"
        case .session: return scope == SessionLocalScope.local ? "未命名会话" : "远程会话"
        }
    }

    var resolutionSessionID: String? {
        if case .session(let id) = target { return id }
        return nil
    }

    var resolutionWorkspaceID: String? {
        if case .workspace(let id) = target { return id }
        return workspaceID
    }
}

struct TaskNotificationPreferencesPayload: Codable, Equatable {
    var masterEnabled: Bool = false
    var defaults: TaskNotificationCategoryValues = TaskNotificationCategoryValues()
    var workspaceOverrides: [String: [String: TaskNotificationOverride]] = [:]
    var sessionOverrides: [String: [String: TaskNotificationOverride]] = [:]

    init() {}

    private enum CodingKeys: String, CodingKey {
        case masterEnabled
        case defaults
        case workspaceOverrides
        case sessionOverrides
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        masterEnabled = try container.decodeIfPresent(Bool.self, forKey: .masterEnabled) ?? false
        defaults = try container.decodeIfPresent(TaskNotificationCategoryValues.self, forKey: .defaults)
            ?? TaskNotificationCategoryValues()
        workspaceOverrides = try container.decodeIfPresent([String: [String: TaskNotificationOverride]].self,
                                                           forKey: .workspaceOverrides) ?? [:]
        sessionOverrides = try container.decodeIfPresent([String: [String: TaskNotificationOverride]].self,
                                                         forKey: .sessionOverrides) ?? [:]
    }
}

/// 任务提醒本地偏好：全局总开关/默认三类型 + 按 scope 隔离的工作区/会话覆盖。
@MainActor
final class TaskNotificationPreferences: ObservableObject {
    static let shared = TaskNotificationPreferences()
    static let storageKey = "harness-mobile.task-notifications.v1"

    @Published private(set) var payload: TaskNotificationPreferencesPayload
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode(TaskNotificationPreferencesPayload.self, from: data) {
            self.payload = decoded
        } else {
            self.payload = TaskNotificationPreferencesPayload()
        }
    }

    var masterEnabled: Bool { payload.masterEnabled }

    func setMasterEnabled(_ enabled: Bool) {
        guard payload.masterEnabled != enabled else { return }
        update { $0.masterEnabled = enabled }
    }

    func defaultEnabled(_ category: TaskNotificationCategory) -> Bool {
        payload.defaults[category]
    }

    func setDefaultEnabled(_ enabled: Bool, for category: TaskNotificationCategory) {
        guard payload.defaults[category] != enabled else { return }
        update { $0.defaults[category] = enabled }
    }

    func overrideValues(scope: String, target: TaskNotificationTarget) -> TaskNotificationOverride {
        switch target {
        case .workspace(let id):
            return payload.workspaceOverrides[scope]?[id] ?? TaskNotificationOverride()
        case .session(let id):
            return payload.sessionOverrides[scope]?[id] ?? TaskNotificationOverride()
        }
    }

    func hasOverride(scope: String, target: TaskNotificationTarget) -> Bool {
        !overrideValues(scope: scope, target: target).isEmpty
    }

    // MARK: 会话信息 Sheet 的静音 / 始终提醒便利入口（仅本地偏好，不写远程）

    /// 静音 = 该会话覆盖三项全 false。
    func isSessionMuted(scope: String, sessionID: String) -> Bool {
        guard !sessionID.isEmpty else { return false }
        let value = overrideValues(scope: scope, target: .session(sessionID))
        return value.completion == false && value.failure == false && value.attention == false
    }

    /// 始终提醒 = 该会话覆盖三项全 true。
    func isSessionAlwaysNotify(scope: String, sessionID: String) -> Bool {
        guard !sessionID.isEmpty else { return false }
        let value = overrideValues(scope: scope, target: .session(sessionID))
        return value.completion == true && value.failure == true && value.attention == true
    }

    /// 静音：写入三项全 false 覆盖；取消静音：清除覆盖，跟随全局 / 工作区默认。
    func setSessionMuted(_ muted: Bool, scope: String, sessionID: String) {
        guard !sessionID.isEmpty else { return }
        if muted {
            saveOverride(TaskNotificationCategoryValues(completion: false, failure: false, attention: false),
                         scope: scope,
                         target: .session(sessionID))
        } else {
            clearOverride(scope: scope, target: .session(sessionID))
        }
    }

    /// 始终提醒：写入三项全 true 覆盖；关闭：清除覆盖，跟随全局 / 工作区默认。
    func setSessionAlwaysNotify(_ enabled: Bool, scope: String, sessionID: String) {
        guard !sessionID.isEmpty else { return }
        if enabled {
            saveOverride(TaskNotificationCategoryValues(completion: true, failure: true, attention: true),
                         scope: scope,
                         target: .session(sessionID))
        } else {
            clearOverride(scope: scope, target: .session(sessionID))
        }
    }

    /// 解析优先级：会话覆盖 > 工作区覆盖 > 全局默认（不含总开关；总开关只在 shouldNotify/发送时门控）。
    func resolvedValues(scope: String, sessionID: String?, workspaceID: String?) -> TaskNotificationCategoryValues {
        let sessionOverride = sessionID.flatMap { id in
            id.isEmpty ? nil : payload.sessionOverrides[scope]?[id]
        }
        let validWorkspaceID: String? = {
            guard let workspaceID, SessionLocalScope.isPinnableWorkspaceID(workspaceID) else { return nil }
            return workspaceID
        }()
        let workspaceOverride = validWorkspaceID.flatMap { id in payload.workspaceOverrides[scope]?[id] }
        var values = payload.defaults
        for category in TaskNotificationCategory.allCases {
            if let sessionValue = sessionOverride?.value(for: category) {
                values[category] = sessionValue
            } else if let workspaceValue = workspaceOverride?.value(for: category) {
                values[category] = workspaceValue
            }
        }
        return values
    }

    func resolvedValues(for context: TaskNotificationTargetContext) -> TaskNotificationCategoryValues {
        resolvedValues(scope: context.scope,
                       sessionID: context.resolutionSessionID,
                       workspaceID: context.resolutionWorkspaceID)
    }

    func shouldNotify(_ category: TaskNotificationCategory,
                      scope: String,
                      sessionID: String,
                      workspaceID: String?) -> Bool {
        guard payload.masterEnabled else { return false }
        return resolvedValues(scope: scope, sessionID: sessionID, workspaceID: workspaceID)[category]
    }

    func saveOverride(_ values: TaskNotificationCategoryValues,
                      scope: String,
                      target: TaskNotificationTarget) {
        let override = TaskNotificationOverride(completion: values.completion,
                                                failure: values.failure,
                                                attention: values.attention)
        update { payload in
            switch target {
            case .workspace(let id):
                guard SessionLocalScope.isPinnableWorkspaceID(id) else { return }
                var scoped = payload.workspaceOverrides[scope] ?? [:]
                scoped[id] = override
                payload.workspaceOverrides[scope] = scoped
            case .session(let id):
                guard !id.isEmpty else { return }
                var scoped = payload.sessionOverrides[scope] ?? [:]
                scoped[id] = override
                payload.sessionOverrides[scope] = scoped
            }
        }
    }

    func clearOverride(scope: String, target: TaskNotificationTarget) {
        update { payload in
            switch target {
            case .workspace(let id):
                guard var scoped = payload.workspaceOverrides[scope] else { return }
                scoped.removeValue(forKey: id)
                if scoped.isEmpty { payload.workspaceOverrides.removeValue(forKey: scope) }
                else { payload.workspaceOverrides[scope] = scoped }
            case .session(let id):
                guard var scoped = payload.sessionOverrides[scope] else { return }
                scoped.removeValue(forKey: id)
                if scoped.isEmpty { payload.sessionOverrides.removeValue(forKey: scope) }
                else { payload.sessionOverrides[scope] = scoped }
            }
        }
    }

    private func update(_ mutate: (inout TaskNotificationPreferencesPayload) -> Void) {
        var next = payload
        mutate(&next)
        guard next != payload else { return }
        payload = next
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(payload) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

// MARK: - 通知目的地 / 权限

enum TaskNotificationDestination: Equatable {
    case local(sessionID: String)
    case remote(profileID: UUID, sessionID: String)

    var scopeKey: String {
        switch self {
        case .local: return SessionLocalScope.local
        case .remote(let profileID, _): return SessionLocalScope.remote(profileID: profileID)
        }
    }

    var sessionID: String {
        switch self {
        case .local(let sessionID): return sessionID
        case .remote(_, let sessionID): return sessionID
        }
    }

    var isRemote: Bool {
        if case .remote = self { return true }
        return false
    }

    /// userInfo 仅放回跳所需的来源/会话/电脑档案 id，不含正文、路径、主机地址或凭据。
    var userInfo: [AnyHashable: Any] {
        switch self {
        case .local(let sessionID):
            return [
                Self.sourceKey: "local",
                Self.sessionKey: sessionID,
            ]
        case .remote(let profileID, let sessionID):
            return [
                Self.sourceKey: "remote",
                Self.sessionKey: sessionID,
                Self.profileKey: profileID.uuidString,
            ]
        }
    }

    init?(userInfo: [AnyHashable: Any]) {
        guard let source = userInfo[Self.sourceKey] as? String,
              let sessionID = userInfo[Self.sessionKey] as? String,
              !sessionID.isEmpty else { return nil }
        switch source {
        case "local":
            self = .local(sessionID: sessionID)
        case "remote":
            guard let rawProfile = userInfo[Self.profileKey] as? String,
                  let profileID = UUID(uuidString: rawProfile) else { return nil }
            self = .remote(profileID: profileID, sessionID: sessionID)
        default:
            return nil
        }
    }

    private static let sourceKey = "hm_source"
    private static let sessionKey = "hm_session_id"
    private static let profileKey = "hm_profile_id"
}

struct TaskNotificationTapRequest: Identifiable, Equatable {
    let id = UUID()
    let destination: TaskNotificationDestination
}

enum TaskNotificationPermissionState: Equatable {
    case notDetermined
    case authorized
    case provisional
    case ephemeral
    case denied

    init(_ status: UNAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .authorized: self = .authorized
        case .provisional: self = .provisional
        case .ephemeral: self = .ephemeral
        case .denied: self = .denied
        @unknown default: self = .notDetermined
        }
    }

    var allowsDelivery: Bool {
        switch self {
        case .authorized, .provisional, .ephemeral: return true
        case .notDetermined, .denied: return false
        }
    }

    var title: String {
        switch self {
        case .notDetermined: return "尚未请求"
        case .authorized: return "已允许"
        case .provisional: return "临时允许（安静送达）"
        case .ephemeral: return "临时允许（限时）"
        case .denied: return "已拒绝"
        }
    }
}

// MARK: - 协调器（权限、发送、去重、展示/点击回调）

@MainActor
final class TaskNotificationCoordinator: ObservableObject {
    static let shared = TaskNotificationCoordinator()

    @Published private(set) var permission: TaskNotificationPermissionState = .notDetermined
    @Published private(set) var isRequestingPermission = false
    @Published private(set) var permissionError: String?
    @Published private(set) var pendingTapRequest: TaskNotificationTapRequest?

    private let center: UNUserNotificationCenter
    private let bridge = TaskNotificationDelegateBridge.shared
    private let preferences: TaskNotificationPreferences
    private var visibleDestination: TaskNotificationDestination?
    private var recentCategoryDates: [String: Date] = [:]
    /// 本轮结束 / 同一次 attention requestId 在进程存活期间只提醒一次（不随启动扫描历史）。
    private var notifiedEventKeys: Set<String> = []
    private let categoryDedupWindow: TimeInterval = 4

    private init() {
        center = UNUserNotificationCenter.current()
        preferences = TaskNotificationPreferences.shared
        // bridge 由 static shared 与 self.bridge 强持有；AppDelegate 也会在启动最早时设置同一 delegate。
        center.delegate = bridge
    }

    var hasPendingTapRequest: Bool { pendingTapRequest != nil }

    func refreshPermission() async {
        let settings = await center.notificationSettings()
        permission = TaskNotificationPermissionState(settings.authorizationStatus)
    }

    /// 仅用户在设置页点击「允许通知」或打开总开关时调用；不会在启动时自动弹权限框。
    func requestPermission() async {
        guard !isRequestingPermission else { return }
        permissionError = nil
        let settings = await center.notificationSettings()
        permission = TaskNotificationPermissionState(settings.authorizationStatus)
        guard permission == .notDetermined else { return }
        isRequestingPermission = true
        defer { isRequestingPermission = false }
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            permissionError = "无法请求通知权限：\(error.localizedDescription)"
        }
        await refreshPermission()
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    func updateVisibleDestination(_ destination: TaskNotificationDestination?) {
        visibleDestination = destination
    }

    func presentationOptions(for userInfo: [AnyHashable: Any]) -> UNNotificationPresentationOptions {
        if let destination = TaskNotificationDestination(userInfo: userInfo),
           shouldSuppress(destination: destination) {
            return []
        }
        return [.banner, .list, .sound]
    }

    func handleNotificationTap(userInfo: [AnyHashable: Any]) {
        guard let destination = TaskNotificationDestination(userInfo: userInfo) else { return }
        pendingTapRequest = TaskNotificationTapRequest(destination: destination)
    }

    func consumePendingTapRequest() -> TaskNotificationTapRequest? {
        let request = pendingTapRequest
        pendingTapRequest = nil
        return request
    }

    /// 发送本机任务通知：总开关、目标级覆盖、系统权限、正在查看抑制、去重全部满足才发送。
    func notify(category: TaskNotificationCategory,
                destination: TaskNotificationDestination,
                title: String,
                workspaceID: String?,
                eventKey: String?) {
        let sessionID = destination.sessionID
        guard !sessionID.isEmpty else { return }
        let scope = destination.scopeKey
        guard preferences.shouldNotify(category,
                                       scope: scope,
                                       sessionID: sessionID,
                                       workspaceID: workspaceID) else { return }
        guard permission.allowsDelivery else { return }
        guard !shouldSuppress(destination: destination) else { return }

        let now = Date()
        pruneDedup(now: now)
        let categoryKey = "\(scope)|\(sessionID)|\(category.rawValue)"
        if let last = recentCategoryDates[categoryKey], now.timeIntervalSince(last) < categoryDedupWindow {
            return
        }
        let trimmedEventKey = eventKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedEventKey.isEmpty {
            let eventStorageKey = "\(categoryKey)|\(trimmedEventKey)"
            if notifiedEventKeys.contains(eventStorageKey) { return }
            notifiedEventKeys.insert(eventStorageKey)
        }
        recentCategoryDates[categoryKey] = now

        let content = UNMutableNotificationContent()
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        content.title = trimmedTitle.isEmpty ? (destination.isRemote ? "远程会话" : "未命名会话") : trimmedTitle
        content.body = category.title
        content.sound = .default
        content.threadIdentifier = "hm.task.\(scope).\(sessionID)"
        content.userInfo = destination.userInfo

        // 标识 = 来源 scope + 会话 + 类别 + 事件键（无事件键的调用用一次性 UUID 兜底）。
        let identifierToken = trimmedEventKey.isEmpty ? "event-\(UUID().uuidString.lowercased())" : trimmedEventKey
        let identifier = "hm.task.\(scope).\(sessionID).\(category.rawValue).\(identifierToken)"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        Task { @MainActor in
            try? await center.add(request)
        }
    }

    private func shouldSuppress(destination: TaskNotificationDestination) -> Bool {
        guard UIApplication.shared.applicationState == .active else { return false }
        return visibleDestination == destination
    }

    private func pruneDedup(now: Date) {
        // 短窗只保留 scope+session+category 的最近时间；事件键只代表本进程真实收到过的轮次/请求，
        // 保留到进程结束，保证同一轮/同一 requestId 不重复提醒，也不做任何历史/启动扫描。
        recentCategoryDates = recentCategoryDates.filter { now.timeIntervalSince($0.value) < categoryDedupWindow * 2 }
    }
}

// MARK: - UNUserNotificationCenterDelegate 桥（强持有；回调主线程完成）

final class TaskNotificationDelegateBridge: NSObject, @preconcurrency UNUserNotificationCenterDelegate {
    static let shared = TaskNotificationDelegateBridge()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let userInfo = notification.request.content.userInfo
        Task { @MainActor in
            let options = TaskNotificationCoordinator.shared.presentationOptions(for: userInfo)
            completionHandler(options)
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let userInfo = response.notification.request.content.userInfo
        let isDefaultAction = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        Task { @MainActor in
            if isDefaultAction {
                TaskNotificationCoordinator.shared.handleNotificationTap(userInfo: userInfo)
            }
            completionHandler()
        }
    }
}

/// 在 App 启动最早阶段设置 delegate；AppDelegate 由 UIApplicationDelegateAdaptor 强持有，delegate 桥由 static shared 强持有。
final class TaskNotificationAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = TaskNotificationDelegateBridge.shared
        Task { @MainActor in
            await TaskNotificationCoordinator.shared.refreshPermission()
        }
        return true
    }
}
