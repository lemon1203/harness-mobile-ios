import Foundation

enum AIHubDirectError: Error, LocalizedError, Equatable {
    case invalidBaseURL
    case invalidTicket
    case invalidRequest(String)
    case invalidCredentials
    case network(String)
    case http(statusCode: Int, code: String?, message: String?, retryAfter: Int?)
    case unauthorized(reason: String)
    case rateLimited(retryAfter: Int?)
    case invalidResponse
    case decryptionFailed
    case unsupportedCompression
    /// 403 明文 `permission-denied`：设备已登录但缺少该操作所需权限（不等于凭据失效）。
    case permissionDenied(required: String?, granted: [String]?, message: String?)
    /// 403 明文 `outside-allowed`：路径不在电脑允许区内。
    case outsideAllowed(message: String?)
    /// 400 `workspace/session-active`：会话仍有运行中活动；`activity`/`sessionId` 来自 `error.details`。
    case sessionActive(message: String?, sessionId: String?, activity: [AIHubSessionActivity])

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            return "AI Hub 地址无效：需要 http/https 且包含主机名。"
        case .invalidTicket:
            return "配对票据无效：需要 32 字节 base64url（43 个字符）。"
        case .invalidRequest(let message):
            return message
        case .invalidCredentials:
            return "本机保存的 AI Hub 凭据无效，请重新扫码配对。"
        case .network(let message):
            return "无法连接 AI Hub：\(message)"
        case .http(let statusCode, let code, let message, _):
            if let code {
                switch code {
                case "e2ee-clock-skew":
                    return "本机与电脑的时钟偏差过大，请校准系统时间后重试。"
                case "e2ee-replay":
                    return "请求被拒绝（疑似重复请求），请重试。"
                case "e2ee-required":
                    return "电脑要求使用加密请求（e2ee-required）。"
                case "e2ee-bad-envelope":
                    return "请求信封无效（e2ee-bad-envelope）。"
                case "e2ee-bad-signature":
                    return "请求签名无效（e2ee-bad-signature）。"
                case "e2ee-unknown-device":
                    return "电脑无法识别这台设备的密钥，请重新扫码配对。"
                case "e2ee-decrypt-failed":
                    return "电脑无法解密请求（e2ee-decrypt-failed）。"
                case "legacy-pairing-retired":
                    return "这张二维码已过期，请重新扫描电脑面板上当前的二维码。"
                case "pairing-code-retired":
                    return "六位配对码已停用，请重新扫描电脑面板上当前的二维码。"
                case "directory-picker/unreadable":
                    return "无法读取该目录，可能不存在或没有访问权限。"
                case "directory-picker/exists":
                    return "同名文件夹已存在，请换一个名称。"
                case "directory-picker/create-failed":
                    return "无法创建文件夹，请检查名称或目录权限后重试。"
                case "directory-picker/unavailable":
                    return "当前电脑端宿主不支持目录浏览。"
                case "workspace/invalid-path":
                    return "目录路径无效或不在允许范围内，请重新选择远程目录。"
                default:
                    break
                }
            }
            if let message {
                let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
            if let code, !code.isEmpty { return "AI Hub 请求失败（\(code)）" }
            return "AI Hub 请求失败（HTTP \(statusCode)）"
        case .permissionDenied(let required, _, _):
            let need = required?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let need, !need.isEmpty {
                return "当前配对权限不足（需要 \(need) 权限）。请在电脑端插件把本设备调到「完整」档或重新配对。"
            }
            return "当前配对权限不足，无法执行该操作。请在电脑端插件把本设备调到「完整」档或重新配对。"
        case .outsideAllowed(let message):
            if let message {
                let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return "路径受限：\(trimmed)" }
            }
            return "该路径不在电脑允许访问的目录范围内。"
        case .sessionActive(let message, _, let activity):
            let summary = activity.map(\.summaryText).joined(separator: "、")
            if !summary.isEmpty {
                return "这个会话仍有任务在运行（\(summary)），请先停止运行中的任务后再归档。"
            }
            if let message {
                let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return "这个会话仍有任务在运行：\(trimmed)" }
            }
            return "这个会话仍有任务在运行，请先停止运行中的任务后再归档。"
        case .unauthorized(let reason):
            switch reason {
            case "device-revoked":
                return "这台设备已被解除绑定，请重新扫码配对。"
            case "device-expired":
                return "设备授权已过期，请重新扫码配对。"
            case "unauthorized":
                return "设备凭据无效或缺失，请重新扫码配对。"
            case "credential-unknown":
                return "电脑上找不到这台设备的凭据，请重新扫码配对。"
            case "配对码错误":
                return "配对码错误，请重新扫描电脑面板上当前的二维码。"
            default:
                let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? "设备未授权，请重新扫码配对。" : "设备未授权：\(trimmed)"
            }
        case .rateLimited(let retryAfter):
            if let retryAfter, retryAfter >= 0 {
                return "尝试过于频繁，请稍后在 \(retryAfter) 秒后重试。"
            }
            return "尝试过于频繁，请稍后再试。"
        case .invalidResponse:
            return "AI Hub 返回了无法识别的响应。"
        case .decryptionFailed:
            return "AI Hub 响应解密或认证失败。"
        case .unsupportedCompression:
            return "AI Hub 返回了当前版本不支持的压缩响应。"
        }
    }

    // MARK: - 只读分类访问（供 RemoteConnectionState/UI 判定，不依赖字符串猜测）

    var httpStatusCode: Int? {
        switch self {
        case .http(let statusCode, _, _, _): return statusCode
        case .permissionDenied, .outsideAllowed: return 403
        case .sessionActive: return 400
        default: return nil
        }
    }

    var failureCode: String? {
        switch self {
        case .http(_, let code, _, _): return code
        case .permissionDenied: return "permission-denied"
        case .outsideAllowed: return "outside-allowed"
        case .sessionActive: return "workspace/session-active"
        case .unauthorized(let reason): return reason
        default: return nil
        }
    }

    var requiredPermission: String? {
        if case .permissionDenied(let required, _, _) = self { return required }
        return nil
    }

    var grantedPermissions: [String]? {
        if case .permissionDenied(_, let granted, _) = self { return granted }
        return nil
    }

    var sessionActivity: [AIHubSessionActivity] {
        if case .sessionActive(_, _, let activity) = self { return activity }
        return []
    }

    var activitySessionID: String? {
        if case .sessionActive(_, let sessionId, _) = self { return sessionId }
        return nil
    }

    var isPermissionDenied: Bool {
        if case .permissionDenied = self { return true }
        return false
    }

    var isOutsideAllowed: Bool {
        if case .outsideAllowed = self { return true }
        return false
    }

    var isSessionActive: Bool {
        if case .sessionActive = self { return true }
        return false
    }

    /// 401 类 / 本机凭据不可用：远程状态应转为 needsRepair、请用户重新配对。
    var requiresRepair: Bool {
        switch self {
        case .unauthorized, .invalidCredentials, .invalidBaseURL:
            return true
        default:
            return false
        }
    }
}
