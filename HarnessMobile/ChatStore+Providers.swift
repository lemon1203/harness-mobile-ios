import Foundation
import Combine
import SwiftUI
import UIKit

private struct ProviderSettingsSnapshot {
    let providers: JSONObject
    let revision: Int?
    let schema: Any?
}

@MainActor
extension ConversationStore {

    // MARK: - 官方模型提供商管理（settings/update + credentials/set）

    /// 新增供应商时生成一次性的稳定身份；与显示名称无关，避免重名/大小写/空格/非 ASCII 归一化撞到已有 id 或 Keychain 引用。
    nonisolated static func newProviderIdentity() -> (id: String, keyRef: String) {
        let token = UUID().uuidString.lowercased()
        let compact = token.replacingOccurrences(of: "-", with: "").uppercased()
        return ("provider-\(token)", "PROVIDER_\(compact)_API_KEY")
    }

    /// 旧配置缺少 apiKeyEnv 时的回退引用：按 provider id 的 Unicode 标量编码，稳定且不会因显示名相同而共用 Key。
    nonisolated static func providerIdentity(from providerID: String) -> (id: String, keyRef: String) {
        let encoded = providerID.unicodeScalars.map { String(format: "%04X", $0.value) }.joined(separator: "_")
        let suffix = encoded.isEmpty ? "UNKNOWN" : encoded
        return (providerID, "PROVIDER_\(suffix)_API_KEY")
    }

    private static func providerKeyRef(of provider: JSONObject, id: String) -> String {
        if let raw = provider["apiKeyEnv"] as? String, !raw.isEmpty { return raw }
        return ConversationStore.providerIdentity(from: id).keyRef
    }

    nonisolated static func storedOfficialDeepSeekKeyExists() -> Bool {
        let saved = KeychainStore.readProviderKey(ref: OfficialDeepSeekProvider.keyRef) ?? ""
        return !saved.isEmpty
    }

    /// DSH 官方内置 DeepSeek 不属于 llm-pi-ai 配置；只写官方凭据并刷新目录，不触碰任何自定义供应商。
    func saveOfficialDeepSeekKey(_ value: String) async throws {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw WebEngineError(message: "请输入 DeepSeek API Key")
        }
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        do {
            _ = try await client.call("credentials/set", args: [
                "ref": OfficialDeepSeekProvider.keyRef,
                "value": key,
            ])
        } catch {
            throw WebEngineError(message: "保存 DeepSeek API Key 到引擎失败：\(error.localizedDescription)")
        }

        do {
            try KeychainStore.saveProviderKey(key, ref: OfficialDeepSeekProvider.keyRef)
            hasOfficialDeepSeekKey = true
        } catch {
            refreshOfficialDeepSeekKeyState()
            // 官方凭据已经写入引擎，仍刷新目录；本机记忆失败只通过 hasOfficialDeepSeekKey 和错误提示表达。
            await refreshAfterProviderChange()
            throw WebEngineError(message: "引擎已保存但本机未记住 DeepSeek API Key（Keychain 保存失败：\(error.localizedDescription)）。请重新打开输入。")
        }

        await refreshAfterProviderChange()
    }

    private func providerSettingsSnapshot(_ client: ChatTransport) async throws -> ProviderSettingsSnapshot {
        let raw = try await client.call("settings/describe")
        guard let described = raw as? JSONObject,
              let namespaces = described["namespaces"] as? [JSONObject],
              let ns = namespaces.first(where: { $0["ns"] as? String == "llm-pi-ai" }),
              let value = ns["value"] as? JSONObject else {
            throw WebEngineError(message: "读取供应商设置失败：未找到模型供应商配置")
        }
        let providers: JSONObject
        if let rawProviders = value["providers"] {
            guard let dict = rawProviders as? JSONObject else {
                throw WebEngineError(message: "读取供应商设置失败：供应商列表格式异常")
            }
            providers = dict
        } else {
            providers = [:]
        }
        return ProviderSettingsSnapshot(providers: providers, revision: ns["revision"] as? Int, schema: ns["schema"])
    }

    func loadProviderConfigs() async -> [ProviderConfigDraft] {
        guard let client else { return [] }
        do {
            let snapshot = try await providerSettingsSnapshot(client)
            providerReasoningLevels = ProviderModelSchema.reasoningLevels(from: snapshot.schema)
            let providers = snapshot.providers
            var rows: [ProviderConfigDraft] = []
            for (id, raw) in providers {
                guard let p = raw as? JSONObject else { continue }
                let display = p["displayName"] as? String ?? id
                let api = p["api"] as? String ?? "openai-completions"
                let baseURL = p["baseURL"] as? String ?? ""
                let keyRef = ConversationStore.providerKeyRef(of: p, id: id)
                var models: [ModelConfigDraft] = []
                for m in p["models"] as? [JSONObject] ?? [] {
                    guard let mid = m["id"] as? String else { continue }
                    let rawName = (m["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let name = rawName.isEmpty ? mid : rawName
                    let input = m["input"] as? [String] ?? ["text"]
                    var reasoningEnabled = false
                    var efforts: [ReasoningEffortDraft] = []
                    if let map = m["reasoningEfforts"] as? JSONObject {
                        reasoningEnabled = true
                        let orderedKeys = ProviderModelSchema.orderedEffortKeys(Array(map.keys))
                        efforts = orderedKeys.map { level in
                            let rawWire = map[level]
                            let wire: String?
                            if level == "off" || rawWire is NSNull {
                                wire = nil
                            } else if let text = rawWire as? String {
                                wire = text
                            } else {
                                wire = nil
                            }
                            return ReasoningEffortDraft(level: level, apiValue: wire)
                        }
                    }
                    models.append(ModelConfigDraft(
                        id: mid, name: name,
                        includeText: input.contains("text"),
                        includeImage: input.contains("image"),
                        contextWindow: ModelCapacity.positiveInt(from: m["contextWindow"]),
                        maxTokens: ModelCapacity.positiveInt(from: m["maxTokens"]),
                        reasoningEnabled: reasoningEnabled,
                        efforts: efforts
                    ))
                }
                rows.append(ProviderConfigDraft(id: id, displayName: display, api: api, baseURL: baseURL, keyRef: keyRef, models: models))
            }
            return rows.sorted { $0.displayName.localizedCompare($1.displayName) == .orderedAscending }
        } catch {
            errorText = error.localizedDescription
            return []
        }
    }

    /// 通过官方 RPC `llm/discoverModels` 用当前表单草稿探测可用模型（不再走裸 GET /models）。
    /// `provider` 仅在编辑已有供应商时传入；新供应商用当前 baseURL/api/apiKey 探测。
    func discoverModels(provider: String? = nil,
                        baseURL: String,
                        api: String,
                        apiKey: String) async throws -> [DiscoveredModel] {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let trimmedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBaseURL.isEmpty else {
            throw WebEngineError(message: "请先填写 API 地址，再获取。")
        }
        let trimmedAPI = api.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var request: JSONObject = [
            "baseURL": trimmedBaseURL,
            "api": trimmedAPI.isEmpty ? "openai-completions" : trimmedAPI,
        ]
        // 留空时不发空串：编辑已有供应商时让引擎按 provider 回退到电脑/引擎已存 Key（pi-ai: apiKey ?? stored.resolveApiKey()）。
        if !trimmedKey.isEmpty {
            request["apiKey"] = trimmedKey
        }
        if let trimmedProvider = provider?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedProvider.isEmpty {
            request["provider"] = trimmedProvider
        }
        let raw = try await client.call("llm/discoverModels",
                                        args: ["settingsNs": "llm-pi-ai", "request": request])
        guard let rows = raw as? [JSONObject] else {
            throw WebEngineError(message: "获取模型失败：服务端返回的模型列表格式异常。")
        }
        var seen = Set<String>()
        var models: [DiscoveredModel] = []
        for row in rows {
            guard let id = (row["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty, seen.insert(id).inserted else { continue }
            let rawName = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (rawName?.isEmpty ?? true) ? nil : rawName
            let modalities: [String]?
            if let rawModalities = row["inputModalities"] as? [Any] {
                modalities = rawModalities
                    .compactMap { $0 as? String }
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { !$0.isEmpty }
            } else {
                modalities = nil
            }
            models.append(DiscoveredModel(id: id,
                                          name: name,
                                          contextWindow: ModelCapacity.positiveInt(from: row["contextWindow"]),
                                          maxTokens: ModelCapacity.positiveInt(from: row["maxTokens"]),
                                          inputModalities: modalities))
        }
        return models
    }

    func saveProviderConfig(_ draft: ProviderConfigDraft, apiKey: String?, isNew: Bool) async throws {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let id = draft.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyRef = draft.keyRef
        let displayName = draft.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseURL = draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !keyRef.isEmpty else {
            throw WebEngineError(message: "供应商标识无效，请关闭编辑页后重试")
        }
        guard !displayName.isEmpty, !baseURL.isEmpty else {
            throw WebEngineError(message: "请填写供应商名称与 Base URL")
        }
        guard !draft.models.isEmpty else { throw WebEngineError(message: "请先获取并勾选至少一个模型") }
        let submittedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if isNew && submittedKey.isEmpty {
            throw WebEngineError(message: "请输入 API Key（仅首次需要；保存后会记住）")
        }

        // 以最新服务端配置为基线，只合并当前这一项；绝不把编辑页打开时的旧列表整体写回。
        let before = try await providerSettingsSnapshot(client)
        let oldProvider: JSONObject
        if isNew {
            guard before.providers[id] == nil else {
                throw WebEngineError(message: "添加失败：供应商标识“\(id)”已存在，未覆盖任何已有配置。请关闭并刷新列表后重试。")
            }
            var keyRefInUse = false
            for (otherID, raw) in before.providers where otherID != id {
                guard let other = raw as? JSONObject else { continue }
                if ConversationStore.providerKeyRef(of: other, id: otherID) == keyRef {
                    keyRefInUse = true
                    break
                }
            }
            guard !keyRefInUse else {
                throw WebEngineError(message: "添加失败：API Key 标识与已有供应商冲突，未写入任何配置。请关闭后重试。")
            }
            oldProvider = [:]
        } else {
            guard let stored = before.providers[id] as? JSONObject else {
                throw WebEngineError(message: "保存失败：要编辑的供应商已不存在，未写入任何更改。请关闭并刷新列表后重试。")
            }
            guard ConversationStore.providerKeyRef(of: stored, id: id) == keyRef else {
                throw WebEngineError(message: "保存失败：该供应商的 API Key 标识已被其他操作修改，未覆盖服务端配置。请关闭并刷新列表后重试。")
            }
            oldProvider = stored
        }

        providerReasoningLevels = ProviderModelSchema.reasoningLevels(from: before.schema)
        let api = draft.api.trimmingCharacters(in: .whitespacesAndNewlines)
        let providerAPI = api.isEmpty ? "openai-completions" : api
        var oldModels: [String: JSONObject] = [:]
        for rawModel in oldProvider["models"] as? [JSONObject] ?? [] {
            if let mid = rawModel["id"] as? String { oldModels[mid] = rawModel }
        }
        var modelRows: [JSONObject] = []
        for (modelIndex, model) in draft.models.enumerated() {
            let mid = model.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !mid.isEmpty else { continue }
            let trimmedName = model.name.trimmingCharacters(in: .whitespacesAndNewlines)
            var input: [String] = []
            if model.includeText { input.append("text") }
            if model.includeImage { input.append("image") }
            if input.isEmpty { input = ["text"] }
            var row = oldModels[mid] ?? [:]
            row["id"] = mid
            row["name"] = trimmedName.isEmpty ? mid : trimmedName
            row["input"] = input
            if let contextWindow = model.contextWindow {
                guard contextWindow > 0 else {
                    throw WebEngineError(message: "模型 \(modelIndex + 1)（\(mid)）：上下文窗口必须是正数，例如 131072、256K 或 1M。")
                }
                row["contextWindow"] = contextWindow
            } else {
                row.removeValue(forKey: "contextWindow")
            }
            if let maxTokens = model.maxTokens {
                guard maxTokens > 0 else {
                    throw WebEngineError(message: "模型 \(modelIndex + 1)（\(mid)）：最大输出 token 数必须是正数，例如 8192、64K 或 1M。")
                }
                row["maxTokens"] = maxTokens
            } else {
                row.removeValue(forKey: "maxTokens")
            }
            if model.reasoningEnabled {
                if let validation = ModelProviderSupport.reasoningError(api: providerAPI,
                                                                         efforts: model.efforts,
                                                                         enabled: true) {
                    throw WebEngineError(message: "模型 \(modelIndex + 1)（\(mid)）：\(validation)")
                }
                var map: JSONObject = [:]
                for entry in model.efforts {
                    let level = entry.level.trimmingCharacters(in: .whitespacesAndNewlines)
                    if level == "off" {
                        map[level] = NSNull()
                    } else {
                        map[level] = (entry.apiValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                row["reasoningEfforts"] = map
            } else {
                // 显式 false 才能对内置 catalog 模型强制关闭推理（缺省会继承 catalog），并覆盖旧 map。
                row["reasoningEfforts"] = false
            }
            modelRows.append(row)
        }
        guard !modelRows.isEmpty else { throw WebEngineError(message: "请先获取并勾选至少一个模型") }
        var provider = oldProvider
        provider["displayName"] = displayName
        provider["apiKeyEnv"] = keyRef
        provider["api"] = providerAPI
        provider["baseURL"] = baseURL
        provider["models"] = modelRows

        var providersPatch: JSONObject = [:]
        providersPatch[id] = provider
        var updateArgs: JSONObject = ["ns": "llm-pi-ai", "patch": ["providers": providersPatch]]
        if let revision = before.revision { updateArgs["expectedRevision"] = revision }
        do {
            _ = try await client.call("settings/update", args: updateArgs)
        } catch {
            let detail = error.localizedDescription
            if detail.contains("changed since it was read") || detail.contains("settings/conflict") {
                throw WebEngineError(message: "保存失败：模型供应商设置已被其他操作修改，未覆盖服务端配置。请关闭并刷新列表后重试。")
            }
            throw WebEngineError(message: "保存模型供应商失败：\(detail)")
        }

        // 官方顺序：settings 写入成功后再写凭据；settings 失败不触碰旧 Key。
        if !submittedKey.isEmpty {
            do {
                _ = try await client.call("credentials/set", args: ["ref": keyRef, "value": submittedKey])
            } catch {
                let retryHint = isNew
                    ? "请关闭本页，从列表重新打开该供应商并输入 API Key 保存（服务端配置已保留）。"
                    : "请再次点保存重试写入 API Key。"
                throw WebEngineError(message: "设置已保存但 API Key 写入失败：\(error.localizedDescription)。\(retryHint)")
            }
        }

        let after: ProviderSettingsSnapshot
        do {
            after = try await providerSettingsSnapshot(client)
        } catch {
            throw WebEngineError(message: "保存请求已发送，但回读验证失败：\(error.localizedDescription)。请关闭并刷新列表确认后再操作，避免重复添加。")
        }
        guard let saved = after.providers[id] as? JSONObject,
              ConversationStore.providerKeyRef(of: saved, id: id) == keyRef,
              (saved["displayName"] as? String) == displayName,
              (saved["baseURL"] as? String) == baseURL else {
            throw WebEngineError(message: "保存后回读验证失败：服务端未返回与本次提交一致的供应商配置。请刷新列表核对后再重试。")
        }
        let missingOthers = before.providers.keys.filter { otherID in
            otherID != id && after.providers[otherID] == nil
        }
        guard missingOthers.isEmpty else {
            throw WebEngineError(message: "保存后回读验证失败：检测到原有供应商可能丢失，本次保存未确认成功。请刷新列表核对。")
        }
        await refreshAfterProviderChange()
    }

    /// 删除自定义供应商：先通过 settings/mutate 精确 unset 配置并回读确认，再清理未被其它供应商引用的凭据。
    /// 返回可选 warning（配置已删除但电脑端凭据清理失败）；官方 DeepSeek 禁止在此删除。
    @discardableResult
    func deleteProviderConfig(_ draft: ProviderConfigDraft) async throws -> String? {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let id = draft.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyRef = draft.keyRef.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !keyRef.isEmpty else {
            throw WebEngineError(message: "供应商标识无效，请刷新列表后重试")
        }
        guard id != OfficialDeepSeekProvider.id, keyRef != OfficialDeepSeekProvider.keyRef else {
            throw WebEngineError(message: "DeepSeek 官方供应商不可删除，请在官方卡片内管理 API Key。")
        }

        let before = try await providerSettingsSnapshot(client)
        guard let stored = before.providers[id] as? JSONObject else {
            throw WebEngineError(message: "要删除的供应商已不存在，请刷新后重试。")
        }
        guard ConversationStore.providerKeyRef(of: stored, id: id) == keyRef else {
            throw WebEngineError(message: "要删除的供应商标识已变化，请刷新后重试。")
        }

        var unsetOp: JSONObject = ["op": "unset", "path": ["providers", id]]
        var mutateArgs: JSONObject = [
            "ns": "llm-pi-ai",
            "ops": [unsetOp],
        ]
        if let revision = before.revision { mutateArgs["expectedRevision"] = revision }
        do {
            _ = try await client.call("settings/mutate", args: mutateArgs)
        } catch {
            let detail = error.localizedDescription
            if detail.contains("changed since it was read") || detail.contains("settings/conflict") {
                throw WebEngineError(message: "供应商设置已被其他操作修改，请刷新后重试。")
            }
            throw WebEngineError(message: "删除供应商失败：\(detail)")
        }

        let after: ProviderSettingsSnapshot
        do {
            after = try await providerSettingsSnapshot(client)
        } catch {
            throw WebEngineError(message: "删除请求已发送，但回读验证失败：\(error.localizedDescription)。请刷新列表确认后再操作。")
        }
        guard after.providers[id] == nil else {
            throw WebEngineError(message: "删除后回读验证失败：服务端仍存在该供应商，请刷新列表核对。")
        }
        let missingOthers = before.providers.keys.filter { otherID in
            otherID != id && after.providers[otherID] == nil
        }
        guard missingOthers.isEmpty else {
            throw WebEngineError(message: "删除后回读验证失败：检测到其他供应商意外丢失，请刷新列表核对。")
        }

        var warning: String?
        var keyRefStillUsed = false
        for (otherID, raw) in after.providers where otherID != id {
            guard let other = raw as? JSONObject else { continue }
            if ConversationStore.providerKeyRef(of: other, id: otherID) == keyRef {
                keyRefStillUsed = true
                break
            }
        }
        if !keyRefStillUsed {
            do {
                _ = try await client.call("credentials/unset", args: ["ref": keyRef])
            } catch {
                warning = "供应商配置已删除，但清理电脑上的 API Key 失败：\(error.localizedDescription)"
            }
            // 无论引擎凭据清理是否成功，本机 Keychain 副本都随已删供应商一起清理。
            KeychainStore.deleteProviderKey(ref: keyRef)
        }

        await refreshAfterProviderChange()
        return warning
    }


}
