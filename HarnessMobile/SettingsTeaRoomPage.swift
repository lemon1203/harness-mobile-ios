import SwiftUI
import Foundation

/// 茶话间（局域网 FileBrowser）设置：URL/用户名/启用态存 UserDefaults，密码只存 Keychain；
/// 启用时按后端契约写 `tea-room.json` 与 `network-policy.json`（0600，atomic），停用只删这两个文件。
struct SettingsTeaRoomPage: View {
    private enum Key {
        static let url = "harness-mobile.tea-room.url.v1"
        static let username = "harness-mobile.tea-room.username.v1"
        static let enabled = "harness-mobile.tea-room.enabled.v1"
    }

    private static let defaultURL = "http://192.168.123.2:8080"
    private static let defaultUsername = "agent"

    @State private var urlText = UserDefaults.standard.string(forKey: Key.url) ?? defaultURL
    @State private var username = UserDefaults.standard.string(forKey: Key.username) ?? defaultUsername
    @State private var password = KeychainStore.readTeaRoomPassword() ?? ""
    @State private var isEnabled = UserDefaults.standard.bool(forKey: Key.enabled)
    @State private var notice: String?
    @State private var noticeIsError = false
    @State private var saving = false

    var body: some View {
        Form {
            Section {
                TextField("FileBrowser 地址", text: $urlText)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.URL)
                    .accessibilityLabel("茶话间地址")
                TextField("用户名", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.username)
                    .accessibilityLabel("茶话间用户名")
                SecureField(password.isEmpty ? "密码" : "密码（留空保留已存密码）", text: $password)
                    .textContentType(.password)
                    .accessibilityLabel("茶话间密码")
                Toggle("启用茶话间", isOn: $isEnabled)
                    .tint(HMColor.accent)
            } header: {
                Text("局域网 FileBrowser")
            } footer: {
                Text("仅授权此 URL 的 host 供本机 Agent 访问；保存后即时生效，无需重启 App。密码保存在本机 Keychain；启用时仅在 App 沙盒内写入权限 0600 的运行配置供后端读取，不写入 UserDefaults 或日志。")
            }

            Section {
                VStack(spacing: 0) {
                    Button {
                        save()
                    } label: {
                        HStack {
                            Spacer(minLength: 0)
                            if saving { ProgressView().controlSize(.small) }
                            Text(saving ? "保存中…" : "保存")
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .frame(minHeight: 44)
                    .disabled(saving)
                    .accessibilityLabel("保存茶话间设置")

                    HMDivider()

                    Button(role: .destructive) {
                        disableAndClear()
                    } label: {
                        HStack {
                            Spacer(minLength: 0)
                            Text("停用并清除")
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .frame(minHeight: 44)
                    .disabled(saving)
                    .accessibilityLabel("停用并清除茶话间配置")
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            } footer: {
                Text("停用只删除茶话间运行配置与网络策略这两个文件；Keychain 中的密码保留，方便再次启用。")
            }

            Section {
                Text("用法")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                Text("在聊天里让 Agent 执行 `tea-room status` / `tea-room list` / `tea-room read <path>` / `tea-room write <path> [--text ...]` / `tea-room append ...` 读写茶话间文件。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(HMColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("Agent 命令")
            }

            if let notice {
                Section {
                    Text(notice)
                        .font(.system(size: 13))
                        .foregroundStyle(noticeIsError ? HMColor.danger : HMColor.success)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .navigationTitle("茶话间")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { load() }
    }

    private func load() {
        let defaults = UserDefaults.standard
        urlText = defaults.string(forKey: Key.url) ?? Self.defaultURL
        username = defaults.string(forKey: Key.username) ?? Self.defaultUsername
        isEnabled = defaults.bool(forKey: Key.enabled)
        password = KeychainStore.readTeaRoomPassword() ?? ""
    }

    private func normalizedURL() throws -> (absolute: String, host: String, isHTTP: Bool) {
        let raw = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else {
            throw TeaRoomError.invalidURL
        }
        var folder = components
        folder.path = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        folder.query = nil
        folder.fragment = nil
        guard let absolute = folder.string else { throw TeaRoomError.invalidURL }
        return (absolute, host, scheme == "http")
    }

    private enum TeaRoomError: LocalizedError {
        case invalidURL
        case missingCredentials

        var errorDescription: String? {
            switch self {
            case .invalidURL: return "地址无效：需为 http/https 且包含主机名，不允许在地址中写账号密码。"
            case .missingCredentials: return "请填写用户名和密码。"
            }
        }
    }

    private func dataRoot() throws -> URL {
        let fm = FileManager.default
        let root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("harness-mobile", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// 原子写 + 0600：先临时文件写并 chmod，再 replaceItemAt，避免留下明文可读窗口。
    private func writeProtectedJSON(_ object: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let temp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        try data.write(to: temp, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.replaceItemAt(url, withItemAt: temp, backupItemName: nil, options: [])
        } else {
            try FileManager.default.moveItem(at: temp, to: url)
        }
    }

    @MainActor
    private func save() {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let normalized = try normalizedURL()
            let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectivePassword = password.isEmpty
                ? (KeychainStore.readTeaRoomPassword() ?? "")
                : password
            guard !trimmedUser.isEmpty, !effectivePassword.isEmpty else { throw TeaRoomError.missingCredentials }

            if password.isEmpty {
                // 留空沿用旧密码，不覆写 Keychain。
            } else {
                try KeychainStore.saveTeaRoomPassword(effectivePassword)
            }
            let defaults = UserDefaults.standard
            defaults.set(normalized.absolute, forKey: Key.url)
            defaults.set(trimmedUser, forKey: Key.username)
            defaults.set(isEnabled, forKey: Key.enabled)

            let root = try dataRoot()
            let configURL = root.appendingPathComponent("tea-room.json")
            let policyURL = root.appendingPathComponent("network-policy.json")
            if isEnabled {
                try writeProtectedJSON([
                    "version": 1,
                    "enabled": true,
                    "url": normalized.absolute,
                    "username": trimmedUser,
                    "password": effectivePassword,
                ], to: configURL)
                try writeProtectedJSON([
                    "version": 1,
                    "enabled": true,
                    "allowedHosts": [normalized.host],
                    "allowHttp": normalized.isHTTP,
                    "allowLoopback": false,
                    "allowPrivate": true,
                    "allowMetadata": false,
                    "maxRedirects": 0,
                    "timeoutMs": 15000,
                    "maxResponseBytes": 4194304,
                ], to: policyURL)
                notice = "已保存，可在对话里让 Agent 运行 tea-room status 测试。"
            } else {
                try? FileManager.default.removeItem(at: configURL)
                try? FileManager.default.removeItem(at: policyURL)
                notice = "已保存配置（未启用）。打开「启用茶话间」再保存即可生效。"
            }
            noticeIsError = false
            HMHaptics.success()
        } catch {
            notice = "保存失败：\(error.localizedDescription)"
            noticeIsError = true
            HMHaptics.error()
        }
    }

    @MainActor
    private func disableAndClear() {
        isEnabled = false
        UserDefaults.standard.set(false, forKey: Key.enabled)
        let fm = FileManager.default
        let root = (try? dataRoot()) ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("harness-mobile", isDirectory: true)
        try? fm.removeItem(at: root.appendingPathComponent("tea-room.json"))
        try? fm.removeItem(at: root.appendingPathComponent("network-policy.json"))
        // 密码保留在 Keychain 供再次启用；清空输入框避免留在界面。
        password = ""
        notice = "已停用并清除运行配置与网络策略；Keychain 中的密码已保留。"
        noticeIsError = false
        HMHaptics.tap()
    }
}
