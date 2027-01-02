import Foundation

/// AI Hub 直连协议 v2 的设备凭据。`deviceKeyBase64URL` 是设备主密钥，只能保存在 Keychain。
struct AIHubPairedCredentials: Codable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let instanceId: String
    let deviceId: String
    let deviceCredential: String
    let deviceKeyBase64URL: String
    let keyId: String
    let credentialExpiresAt: Double?
    let hostPlatform: String?
    let serverTime: Double?
    /// 配对时按 serverTime 校准出的时钟偏移（毫秒）；仅本机使用，随凭据加密存 Keychain。
    let clockOffsetMs: Double?
    let lanUrls: [String]?
    let ipv6Candidates: [String]?
    /// 配对响应解封后的权限列表（如 view/files.read/input/files.write/approve）；旧凭据解码为 nil。
    let permissions: [String]?

    init(instanceId: String,
         deviceId: String,
         deviceCredential: String,
         deviceKeyBase64URL: String,
         keyId: String,
         credentialExpiresAt: Double? = nil,
         hostPlatform: String? = nil,
         serverTime: Double? = nil,
         clockOffsetMs: Double? = nil,
         lanUrls: [String]? = nil,
         ipv6Candidates: [String]? = nil,
         permissions: [String]? = nil) {
        self.instanceId = instanceId
        self.deviceId = deviceId
        self.deviceCredential = deviceCredential
        self.deviceKeyBase64URL = deviceKeyBase64URL
        self.keyId = keyId
        self.credentialExpiresAt = credentialExpiresAt
        self.hostPlatform = hostPlatform
        self.serverTime = serverTime
        self.clockOffsetMs = clockOffsetMs
        self.lanUrls = lanUrls
        self.ipv6Candidates = ipv6Candidates
        self.permissions = permissions
    }

    /// 绝不把设备密钥或设备凭据带入日志、错误消息或调试输出。
    var description: String {
        "AIHubPairedCredentials(instanceId: \(instanceId), keyId: \(keyId))"
    }

    var debugDescription: String { description }

    func save(profileID: String) throws {
        let encoded = try JSONEncoder().encode(self)
        try KeychainStore.saveAIHubCredential(encoded.base64EncodedString(), profileID: profileID)
    }

    static func load(profileID: String) -> AIHubPairedCredentials? {
        guard let raw = KeychainStore.readAIHubCredential(profileID: profileID),
              let data = Data(base64Encoded: raw) else { return nil }
        return try? JSONDecoder().decode(AIHubPairedCredentials.self, from: data)
    }

    static func delete(profileID: String) {
        KeychainStore.deleteAIHubCredential(profileID: profileID)
    }
}

/// 服务端 `workspace/session-active` 的活动明细（`details.activity[]`）；只保留可展示的 kind/items。
struct AIHubSessionActivityItem: Equatable {
    let id: String
    let label: String?
}

struct AIHubSessionActivity: Equatable {
    let kind: String
    let items: [AIHubSessionActivityItem]

    /// 给 UI/错误文案用的简短中文摘要（不推断未知 family，原样显示 protocol kind）。
    var summaryText: String {
        let count = items.isEmpty ? 1 : items.count
        switch kind {
        case "turn": return "\(count) 个运行中的回合"
        case "subagent": return "\(count) 个子代理"
        case "job": return "\(count) 个后台任务"
        case "schedule": return "\(count) 个定时任务"
        default: return "\(count) 个 \(kind) 活动"
        }
    }
}

/// 远端消息里的图片块：内联字节（`data`）或分片上传完成后的 `uploadId`（由插件在 session/send 时换回内联）。
struct AIHubOutboundImage: Equatable {
    enum Source: Equatable {
        case inline(Data)
        case uploaded(uploadId: String)
    }

    let mediaType: String
    let name: String?
    let source: Source
}

/// 插件 `POST /api/mobile/v1/session/attachment` 返回的真实历史图片字节。
struct AIHubSessionAttachment: Equatable {
    let mediaType: String
    let name: String?
    let data: Data
}

/// 上传到电脑端本会话收件箱的文件（非图片附件）：路径由宿主落盘返回，供消息正文写成 @提及。
struct AIHubUploadedFile: Equatable {
    let uploadId: String
    let path: String
    let name: String
    let bytes: Int
}

// MARK: - 子代理目录（GET /subagents，只读）

/// 宿主归一化的子代理模式（契约 0.5.238：`one-shot` / `continuable` / `external` / `unknown`）。
enum AIHubSubagentMode: String, Equatable {
    case oneShot = "one-shot"
    case continuable = "continuable"
    case external = "external"
    case unknown = "unknown"

    var displayName: String {
        switch self {
        case .oneShot: return "一次性"
        case .continuable: return "可继续"
        case .external: return "外部任务"
        case .unknown: return "未知"
        }
    }
}

/// `/subagents` 的 `capabilities`（仅保留布尔位原值；本切片只读，不据此开放发送/打断）。
struct AIHubSubagentCapabilities: Equatable {
    let images: Bool?
    let delivery: Bool?
    let queue: Bool?
    let steer: Bool?

    init(images: Bool? = nil,
         delivery: Bool? = nil,
         queue: Bool? = nil,
         steer: Bool? = nil) {
        self.images = images
        self.delivery = delivery
        self.queue = queue
        self.steer = steer
    }

    static func parse(_ raw: Any?) -> AIHubSubagentCapabilities? {
        guard let obj = raw as? JSONObject else { return nil }
        return AIHubSubagentCapabilities(images: obj["images"] as? Bool,
                                         delivery: obj["delivery"] as? Bool,
                                         queue: obj["queue"] as? Bool,
                                         steer: obj["steer"] as? Bool)
    }
}

/// `/subagents` 的 `kind:'child'` 条目；`kind:'diagnostic'` 与坏条目直接跳过。
struct AIHubSubagentEntry: Identifiable, Equatable {
    let id: String
    let mode: AIHubSubagentMode
    /// 仅保留真实 `"running"` / `"inactive"`；未知或缺失归 nil（UI 不显示 activity）。
    let activity: String?
    let hasChildren: Bool?
    let label: String?
    let name: String?
    let parentSessionId: String?
    let depth: Int?
    let targetAvailable: Bool?

    /// 标题优先级 `label`（任务说明）→ `name`（短名）→ `id`，绝不编造名称。
    var title: String {
        if let label, !label.isEmpty { return label }
        if let name, !name.isEmpty { return name }
        return id
    }

    var activityText: String? {
        switch activity {
        case "running": return "运行中"
        case "inactive": return "空闲"
        default: return nil
        }
    }

    /// 副行：`mode` 中文必有，`activity` 只在真实存在时以 ` · ` 拼接。
    var subtitle: String {
        if let activityText { return "\(mode.displayName) · \(activityText)" }
        return mode.displayName
    }

    static func parse(_ obj: JSONObject) -> AIHubSubagentEntry? {
        guard (obj["kind"] as? String) == "child",
              let id = trimmedNonEmpty(obj["id"]) else { return nil }
        let mode = AIHubSubagentMode(rawValue: (obj["mode"] as? String) ?? "") ?? .unknown
        let rawActivity = obj["activity"] as? String
        let activity: String? = (rawActivity == "running" || rawActivity == "inactive") ? rawActivity : nil
        var depth: Int? = nil
        if !(obj["depth"] is Bool), let value = obj["depth"] as? Int, value >= 1 {
            depth = value
        }
        return AIHubSubagentEntry(
            id: id,
            mode: mode,
            activity: activity,
            hasChildren: obj["hasChildren"] as? Bool,
            label: trimmedNonEmpty(obj["label"]),
            name: trimmedNonEmpty(obj["name"]),
            parentSessionId: trimmedNonEmpty(obj["parentSessionId"]) ?? trimmedNonEmpty(obj["parentId"]),
            depth: depth,
            targetAvailable: obj["targetAvailable"] as? Bool
        )
    }

    private static func trimmedNonEmpty(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }
}

/// `GET /subagents` 归一化目录。`nil` 解析结果代表旧宿主/坏响应（上层静默不渲染）。
struct AIHubSubagentDirectory: Equatable {
    let entries: [AIHubSubagentEntry]
    let parentAvailable: Bool?
    let rootSessionId: String?
    let capabilities: AIHubSubagentCapabilities?

    init(entries: [AIHubSubagentEntry],
         parentAvailable: Bool? = nil,
         rootSessionId: String? = nil,
         capabilities: AIHubSubagentCapabilities? = nil) {
        self.entries = entries
        self.parentAvailable = parentAvailable
        self.rootSessionId = rootSessionId
        self.capabilities = capabilities
    }

    /// 容错解析：缺 `entries` 或非数组返回 nil；数组内逐条跳过坏项/非 child/重复 id（最多 2000 条）。
    static func parse(_ response: JSONObject) -> AIHubSubagentDirectory? {
        guard (response["ok"] as? Bool) != false,
              let rawEntries = response["entries"] as? [Any] else { return nil }
        var entries: [AIHubSubagentEntry] = []
        var seenIDs = Set<String>()
        for item in rawEntries {
            guard let obj = item as? JSONObject,
                  let entry = AIHubSubagentEntry.parse(obj),
                  !seenIDs.contains(entry.id) else { continue }
            seenIDs.insert(entry.id)
            entries.append(entry)
            if entries.count >= 2000 { break }
        }
        let rootID = (response["rootSessionId"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return AIHubSubagentDirectory(
            entries: entries,
            parentAvailable: response["parentAvailable"] as? Bool,
            rootSessionId: (rootID?.isEmpty == false) ? rootID : nil,
            capabilities: AIHubSubagentCapabilities.parse(response["capabilities"])
        )
    }

    /// 只读展示行纯 helper：父会话自身是子代理、请求失败/旧宿主（nil）、空目录均返回空数组（不放假行）。
    static func displayEntries(from directory: AIHubSubagentDirectory?,
                               parentIsSubagent: Bool = false) -> [AIHubSubagentEntry] {
        guard !parentIsSubagent, let directory else { return [] }
        return directory.entries
    }

    /// SessionInfo 子代理节可见性：仅远程非子会话且有真实行时渲染整节。
    static func shouldRenderSection(isRemoteSession: Bool,
                                    parentIsSubagent: Bool = false,
                                    entries: [AIHubSubagentEntry]) -> Bool {
        isRemoteSession && !parentIsSubagent && !entries.isEmpty
    }
}
