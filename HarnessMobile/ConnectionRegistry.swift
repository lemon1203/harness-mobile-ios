import SwiftUI
import UIKit

@MainActor
final class ConnectionRegistry: ObservableObject {
    @Published private(set) var profiles: [ConnectionProfile] = []
    private var states: [UUID: RemoteConnectionState] = [:]
    private let defaultsKey = "harness-mobile.remote-profiles.v1"

    init() { load() }

    func state(for id: UUID) -> RemoteConnectionState {
        if let existing = states[id] { return existing }
        let credentials = AIHubPairedCredentials.load(profileID: id.uuidString)
        let created = RemoteConnectionState(hasCredential: credentials != nil,
                                            grantedPermissions: RemoteConnectionState.permissionSet(from: credentials?.permissions))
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
    func upsertPaired(profileID: UUID,
                      name: String,
                      baseURL: URL,
                      instanceId: String,
                      candidates: [AIHubPairingCandidate] = []) -> ConnectionProfile {
        let normalized = AIHubDirectAddress.normalizedBaseURL(from: baseURL.absoluteString) ?? baseURL
        let host = normalized.host ?? baseURL.host ?? ""
        let scheme = normalized.scheme?.lowercased() ?? "http"
        let port = normalized.port ?? (scheme == "https" ? 443 : 80)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? "远程电脑" : trimmedName
        let pairedAt = Date().timeIntervalSince1970
        var lines = RemoteNetworkLine.lines(from: candidates)
        if lines.isEmpty {
            lines = RemoteNetworkLine.lines(from: [AIHubPairingCandidate(url: normalized,
                                                                        urlString: normalized.absoluteString,
                                                                        label: "当前线路")])
        } else if !lines.contains(where: { $0.urlString == normalized.absoluteString }) {
            lines.append(RemoteNetworkLine(urlString: normalized.absoluteString, label: "当前线路"))
        }

        if let index = profiles.firstIndex(where: { $0.id == profileID }) {
            profiles[index].name = displayName
            profiles[index].host = host
            profiles[index].port = port
            profiles[index].baseURLString = normalized.absoluteString
            profiles[index].instanceId = instanceId
            profiles[index].pairedAt = pairedAt
            profiles[index].candidateLines = lines
            save()
            state(for: profileID).markPaired(profileID: profileID)
            return profiles[index]
        }

        let profile = ConnectionProfile(id: profileID,
                                        name: displayName,
                                        host: host,
                                        port: port,
                                        baseURLString: normalized.absoluteString,
                                        instanceId: instanceId,
                                        pairedAt: pairedAt,
                                        candidateLines: lines)
        profiles.append(profile)
        save()
        state(for: profileID).markPaired(profileID: profileID)
        return profile
    }

    /// 手动切换同一台电脑的直连线路：只改 baseURL/host/port，不动 Keychain 凭据与 instanceId。
    func selectLine(profileID: UUID,
                    urlString: String,
                    mode: RemoteNetworkSelectionMode? = nil) -> ConnectionProfile? {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }),
              let url = AIHubDirectAddress.normalizedBaseURL(from: urlString) else { return nil }
        let scheme = url.scheme?.lowercased() ?? "http"
        profiles[index].baseURLString = url.absoluteString
        profiles[index].host = url.host ?? ""
        profiles[index].port = url.port ?? (scheme == "https" ? 443 : 80)
        if let mode { profiles[index].lineMode = mode }
        save()
        return profiles[index]
    }

    /// 只更新自动/手动模式；不触碰当前线路地址或 Keychain 凭据。
    func setLineMode(profileID: UUID, mode: RemoteNetworkSelectionMode) -> ConnectionProfile? {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return nil }
        profiles[index].lineMode = mode
        save()
        return profiles[index]
    }

    /// 用 /connection-info 的最新地址替换候选（并保留当前 baseURL），不动 baseURL/lineMode/凭据。
    func replaceCandidateLines(profileID: UUID, lines: [RemoteNetworkLine]) -> ConnectionProfile? {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return nil }
        var merged: [RemoteNetworkLine] = []
        var seen = Set<String>()
        func append(_ line: RemoteNetworkLine) {
            guard let url = AIHubDirectAddress.normalizedBaseURL(from: line.urlString),
                  seen.insert(url.absoluteString).inserted else { return }
            merged.append(RemoteNetworkLine(urlString: url.absoluteString,
                                            label: line.label,
                                            kind: line.kind))
        }
        for line in lines { append(line) }
        if let current = profiles[index].resolvedBaseURL {
            let currentURL = current.absoluteString
            let existing = lines.first(where: { $0.urlString == currentURL })
            append(RemoteNetworkLine(urlString: currentURL,
                                     label: existing?.label ?? "当前线路",
                                     kind: existing?.kind ?? ConnectionProfile.inferKind(from: existing?.label ?? "")))
        }
        profiles[index].candidateLines = merged
        save()
        return profiles[index]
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

    /// 只改用户起的电脑显示名，不触碰地址、线路或凭据。
    func rename(profileID: UUID, to rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[index].name = name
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
