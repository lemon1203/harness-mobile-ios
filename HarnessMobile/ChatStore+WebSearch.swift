import Foundation
import Combine
import SwiftUI
import UIKit

@MainActor
extension ConversationStore {

    // MARK: - 本机扩展：网页搜索与获取（仅影响本机 DSH）

    struct WebSearchSettings: Equatable {
        var webValues: JSONObject = [:]
        var pluginValues: JSONObject? = nil
        var pluginAvailable: Bool = false
        static let supportedEngineIDs: [String] = WebSearchEngineSpecs.defaultOrder
        static let engineKeyFields: [String: String] = WebSearchEngineSpecs.keyFieldsByEngine()

        var searchProvider: String? { stringValue(webValues["searchProvider"]) }
        var fetchProvider: String? { stringValue(webValues["fetchProvider"]) }
        var searxngURLs: String {
            guard let raw = stringValue(pluginValues?["searxngApiKey"]) else { return "" }
            return raw.split(whereSeparator: { $0.isNewline })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
        }
        var hasSearxngURLs: Bool { !searxngURLs.isEmpty }
        func isEngineConfigured(engine: String) -> Bool {
            guard Self.supportedEngineIDs.contains(engine) else { return false }
            if engine == "searxng" { return hasSearxngURLs }
            guard let field = Self.engineKeyFields[engine] else { return false }
            return stringValue(pluginValues?[field]) != nil
        }
        func hasKey(for engine: String) -> Bool { isEngineConfigured(engine: engine) }
        var configuredEngineIDs: [String] {
            return Self.supportedEngineIDs.filter { isEngineConfigured(engine: $0) }
        }
        var configuredEngineCount: Int { configuredEngineIDs.count }
        var providerOrder: [String] {
            guard let raw = pluginValues?["providerOrder"] as? [String] else {
                return WebSearchEngineSpecs.normalizedOrder(nil)
            }
            return WebSearchEngineSpecs.normalizedOrder(raw)
        }
        var enableFetch: Bool {
            guard let value = pluginValues?["enableFetch"] else { return true }
            if let bool = value as? Bool { return bool }
            if let number = value as? NSNumber { return number.boolValue }
            return true
        }

        private func stringValue(_ value: Any?) -> String? {
            guard let value else { return nil }
            if let text = value as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            return nil
        }

        static func == (lhs: WebSearchSettings, rhs: WebSearchSettings) -> Bool {
            return lhs.pluginAvailable == rhs.pluginAvailable
                && lhs.searchProvider == rhs.searchProvider
                && lhs.fetchProvider == rhs.fetchProvider
                && lhs.searxngURLs == rhs.searxngURLs
                && lhs.configuredEngineIDs == rhs.configuredEngineIDs
                && lhs.providerOrder == rhs.providerOrder
                && lhs.enableFetch == rhs.enableFetch
        }
    }

    struct WebSearchKeyTestResult: Identifiable, Equatable {
        let id = UUID()
        let key: String
        let ok: Bool
        let ms: Int?
        let results: Int?
        let error: String?
    }

    struct WebSearchKeyTestReport: Equatable {
        let engine: String
        let results: [WebSearchKeyTestResult]
    }

    private static let webSearchWebNamespace = "web"
    private static let webSearchFreeNamespace = "web-search-free"
    private static let webSearchTestRoute = "/api/web-search-free/test-keys"

    private struct WebSettingsSnapshot {
        let web: JSONObject
        let webRevision: Int?
        let free: JSONObject?
        let freeRevision: Int?
    }

    private func webSettingsSnapshot(_ client: ChatTransport) async throws -> WebSettingsSnapshot {
        let raw = try await client.call("settings/describe")
        guard let described = raw as? JSONObject,
              let namespaces = described["namespaces"] as? [JSONObject] else {
            throw WebEngineError(message: "读取网页搜索设置失败：响应格式异常")
        }
        var web: JSONObject = [:]
        var free: JSONObject? = nil
        var freeRevision: Int? = nil
        var webRevision: Int? = nil
        for ns in namespaces {
            guard let name = ns["ns"] as? String else { continue }
            let revision = (ns["revision"] as? NSNumber)?.intValue
            if name == Self.webSearchWebNamespace {
                if let value = ns["value"] as? JSONObject { web = value }
                webRevision = revision
            } else if name == Self.webSearchFreeNamespace {
                if let value = ns["value"] as? JSONObject {
                    free = value
                    freeRevision = revision
                } else {
                    free = [:]
                    freeRevision = revision
                }
            }
        }
        return WebSettingsSnapshot(web: web, webRevision: webRevision, free: free, freeRevision: freeRevision)
    }

    @discardableResult
    private func mutateWebSettings(_ client: ChatTransport,
                                   namespace: String,
                                   ops: [JSONObject],
                                   expectedRevision: Int?,
                                   label: String) async throws -> Int? {
        guard !ops.isEmpty else { return expectedRevision }
        var args: JSONObject = ["ns": namespace, "ops": ops]
        if let expectedRevision { args["expectedRevision"] = expectedRevision }
        do {
            _ = try await client.call("settings/mutate", args: args)
        } catch {
            let detail = error.localizedDescription
            if detail.contains("changed since it was read") || detail.contains("settings/conflict") {
                throw WebEngineError(message: "\(label)失败：设置已被其他操作修改，请刷新后重试。")
            }
            throw WebEngineError(message: "\(label)失败：\(detail)")
        }
        return expectedRevision
    }

    func loadWebSearchSettings() async -> WebSearchSettings {
        guard let client else { return WebSearchSettings() }
        do {
            let snapshot = try await webSettingsSnapshot(client)
            return WebSearchSettings(webValues: snapshot.web,
                                     pluginValues: snapshot.free,
                                     pluginAvailable: snapshot.free != nil)
        } catch {
            errorText = error.localizedDescription
            return WebSearchSettings()
        }
    }

    func saveWebProviders(searchProvider: String?, fetchProvider: String?) async throws {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let snapshot = try await webSettingsSnapshot(client)
        var ops: [JSONObject] = []
        if let searchProvider, snapshot.web["searchProvider"] as? String != searchProvider {
            ops.append(["op": "set", "path": ["searchProvider"], "value": searchProvider])
        }
        if let fetchProvider, snapshot.web["fetchProvider"] as? String != fetchProvider {
            ops.append(["op": "set", "path": ["fetchProvider"], "value": fetchProvider])
        }
        guard !ops.isEmpty else { return }
        try await mutateWebSettings(client,
                                    namespace: Self.webSearchWebNamespace,
                                    ops: ops,
                                    expectedRevision: snapshot.webRevision,
                                    label: "保存搜索与抓取通道")
    }

    func saveWebSearchFreeConfig(searxngURLs: String,
                                 apiKeys: [String: String],
                                 providerOrder: [String],
                                 enableFetch: Bool) async throws {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let snapshot = try await webSettingsSnapshot(client)
        guard snapshot.free != nil else {
            throw WebEngineError(message: "内置搜索插件未加载，请更新 App 后重试。")
        }
        let normalizedURLs = searxngURLs.split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let normalizedOrder = WebSearchEngineSpecs.normalizedOrder(providerOrder)
        var ops: [JSONObject] = [
            ["op": "set", "path": ["searxngApiKey"], "value": normalizedURLs],
            ["op": "set", "path": ["providerOrder"], "value": normalizedOrder],
            ["op": "set", "path": ["enableFetch"], "value": enableFetch],
        ]
        for engine in WebSearchEngineSpecs.defaultOrder where engine != "searxng" {
            guard let field = WebSearchEngineSpecs.keyField(for: engine),
                  let key = apiKeys[engine]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !key.isEmpty else { continue }
            ops.append(["op": "set", "path": [field], "value": key])
        }
        try await mutateWebSettings(client,
                                    namespace: Self.webSearchFreeNamespace,
                                    ops: ops,
                                    expectedRevision: snapshot.freeRevision,
                                    label: "保存自建搜索配置")
    }

    func clearWebSearchEngineKey(engine: String) async throws {
        guard engine != "searxng", let field = WebSearchEngineSpecs.keyField(for: engine) else {
            throw WebEngineError(message: "该引擎不支持清除 Key。")
        }
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let snapshot = try await webSettingsSnapshot(client)
        guard snapshot.free != nil else {
            throw WebEngineError(message: "内置搜索插件未加载，请更新 App 后重试。")
        }
        try await mutateWebSettings(client,
                                    namespace: Self.webSearchFreeNamespace,
                                    ops: [["op": "set", "path": [field], "value": ""]],
                                    expectedRevision: snapshot.freeRevision,
                                    label: "清除 \(WebSearchEngineSpecs.title(for: engine)) Key")
    }

    func testWebSearchKeys(engine: String, keys: [String]?) async throws -> WebSearchKeyTestReport {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        var body: JSONObject = ["engine": engine]
        if let keys { body["keys"] = keys }
        let raw: Any
        do {
            raw = try await client.rawRouteJSONObjectBare(path: Self.webSearchTestRoute,
                                                          method: "POST",
                                                          body: body,
                                                          timeout: 30)
        } catch let error as WebEngineError where error.statusCode == 404 {
            throw WebEngineError(message: "内置搜索插件未加载，请更新 App。")
        } catch {
            throw WebEngineError(message: "测试 \(WebSearchEngineSpecs.title(for: engine)) 失败：\(error.localizedDescription)")
        }
        guard let payload = raw as? JSONObject else {
            throw WebEngineError(message: "测试响应格式异常，请稍后重试。")
        }
        guard let rows = payload["results"] as? [JSONObject] else {
            throw WebEngineError(message: "测试响应缺少结果列表，请稍后重试。")
        }
        let results: [WebSearchKeyTestResult] = rows.map { row in
            WebSearchKeyTestResult(key: row["key"] as? String ?? "",
                                   ok: (row["ok"] as? Bool) ?? false,
                                   ms: (row["ms"] as? NSNumber)?.intValue,
                                   results: (row["results"] as? NSNumber)?.intValue,
                                   error: row["error"] as? String)
        }
        return WebSearchKeyTestReport(engine: (payload["engine"] as? String) ?? engine,
                                      results: results)
    }

    func saveProvider(id: String, displayName: String, api: String, baseURL: String, apiKey: String,
                      modelIDs: [String], includeImages: Bool, reasoningLevels: [String]) async throws {
        guard let client else { throw WebEngineError(message: "引擎未连接") }
        let providerID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !providerID.isEmpty, !modelIDs.isEmpty else { throw WebEngineError(message: "请填写提供商 ID 与至少一个模型") }
        let keyRef = providerID.uppercased().replacingOccurrences(of: "-", with: "_") + "_API_KEY"
        if !apiKey.isEmpty {
            _ = try await client.call("credentials/set", args: ["ref": keyRef, "value": apiKey])
        }
        let described = try await client.call("settings/describe") as? JSONObject ?? [:]
        var existingProviders: JSONObject = [:]
        for ns in described["namespaces"] as? [JSONObject] ?? [] {
            if ns["ns"] as? String == "llm-pi-ai", let value = ns["value"] as? JSONObject,
               let providers = value["providers"] as? JSONObject {
                existingProviders = providers
            }
        }
        var models: [JSONObject] = []
        for raw in modelIDs where !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let modelID = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            var model: JSONObject = ["id": modelID, "name": modelID, "input": includeImages ? ["text", "image"] : ["text"]]
            if reasoningLevels.isEmpty {
                model["reasoningEfforts"] = false
            } else {
                var efforts: JSONObject = [:]
                for level in reasoningLevels { efforts[level] = level }
                model["reasoningEfforts"] = efforts
            }
            models.append(model)
        }
        var provider: JSONObject = ["displayName": displayName.isEmpty ? providerID : displayName, "apiKeyEnv": keyRef, "api": api, "baseURL": baseURL, "models": models]
        if api.isEmpty { provider.removeValue(forKey: "api") }
        existingProviders[providerID] = provider
        let patch: JSONObject = ["providers": existingProviders]
        _ = try await client.call("settings/update", args: ["ns": "llm-pi-ai", "patch": patch])
        await refreshAfterProviderChange()
    }

    func refreshAfterProviderChange() async {
        guard let client, mux != nil else { return }
        errorText = nil
        do {
            let catalog = try await client.call("models/catalog") as? JSONObject ?? [:]
            parseCatalog(catalog)
            // 引擎连接仍然有效：无模型/无 Key 的配置变化不是连接失败，不得把 isReady 关掉。
            isReady = true
            if let choice = selectedModel {
                if sessionId != nil {
                    // 新配置出现模型且当前有会话：沿用原逻辑应用模型；绑定失败保留真实错误，但不影响引擎就绪态。
                    do {
                        try await applyModel(choice, effort: selectedEffort)
                    } catch {
                        errorText = error.localizedDescription
                    }
                } else if defaultWorkspaceId == nil {
                    // 无会话时仅刷新模型目录与默认工作区，不自动创建/复用空白会话或打开 follow。
                    let workdir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("harness-mobile/workspace", isDirectory: true).path
                    let workspace = await ensureDefaultWorkspace(client, path: workdir)
                    defaultWorkspaceId = workspace?.id
                }
            } else {
                // 仍无可用模型：保持已连接就绪并清空错误；不调用 applyModel、不伪造模型。
                errorText = nil
            }
        } catch {
            errorText = error.localizedDescription
        }
    }


}
