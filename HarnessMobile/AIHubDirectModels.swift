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
