import Foundation

extension AIHubDirectClient {

    /// GET `/api/mobile/v1/agent-presets`（VIEW 权限）→ 宿主 `agentPreset.list` 目录。
    /// 插件 `lib/mobile/session-presets.js:18-57` 透传 `{ok, presets:[{id,trust,isDefault,name?,description?,broken?}], authorable, hasDocument, revision?}`；
    /// 宿主无 roster 时返回合法空列表 `presets: []`，不当成网络错误。
    func agentPresets() async throws -> JSONObject {
        return try await send(method: "GET", path: "agent-presets")
    }
}
