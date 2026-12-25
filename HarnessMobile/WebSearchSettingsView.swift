import SwiftUI

/// 网页搜索与获取：仅配置手机本机 DSH 的 `web` 与 `web-search-free` 设置。
struct WebSearchSettingsView: View {
    enum ProviderKind {
        case search
        case fetch
    }

    private struct ProviderOption: Identifiable {
        let id: String
        let title: String
        let subtitle: String
    }

    private static let searchOptions: [ProviderOption] = [
        ProviderOption(id: "deepseek-search-api", title: "DeepSeek Search API", subtitle: "官方 · 按搜索 API 计费"),
        ProviderOption(id: "deepseek-official", title: "DeepSeek 服务端搜索", subtitle: "官方 · 使用已保存的 DeepSeek 官方 Key"),
        ProviderOption(id: "web-search-free", title: "自建搜索（SearXNG + TinyFish）", subtitle: "手机内置 · 优先 SearXNG，TinyFish 兜底"),
    ]

    private static let fetchOptions: [ProviderOption] = [
        ProviderOption(id: "http", title: "本机直接获取", subtitle: "官方本地抓取 · 免费，不渲染 JS"),
        ProviderOption(id: "deepseek-fetch-api", title: "DeepSeek Fetch API", subtitle: "官方 · 按官方计费"),
        ProviderOption(id: "web-search-free", title: "自建插件抓取", subtitle: "TinyFish 抓取 + 插件回退；SearXNG 只负责搜索"),
    ]

    static func providerLabel(for id: String?, kind: ProviderKind) -> String {
        guard let id else { return "默认（官方）" }
        let options = kind == .search ? searchOptions : fetchOptions
        return options.first(where: { $0.id == id })?.title ?? "自定义（\(id)）"
    }

    @ObservedObject var chat: ChatStore
    @State private var settings = ChatStore.WebSearchSettings()
    @State private var loading = false
    @State private var loadError: String?
    @State private var selectedSearch: String?
    @State private var selectedFetch: String?
    @State private var selectedSearchInitialized = false
    @State private var selectedFetchInitialized = false
    @State private var savingProviders = false
    @State private var providerError: String?
    @State private var providerSuccess = false

    @State private var searxngText = ""
    @State private var tinyfishInput = ""
    @State private var searxngFirst = true
    @State private var enableFetch = true
    @State private var savingCustom = false
    @State private var customError: String?
    @State private var customSuccess = false
    @State private var clearingTinyFish = false
    @State private var showClearTinyFishConfirm = false

    @State private var testingEngine: String?
    @State private var testError: String?
    @State private var testReport: ChatStore.WebSearchKeyTestReport?

    var body: some View {
        SettingsDetailScaffold(title: "网页搜索与获取") {
            VStack(alignment: .leading, spacing: 14) {
                HMNotice(text: "仅影响手机本机 Agent；远程电脑使用电脑上的搜索配置。", tone: .info, icon: "iphone")

                if let loadError {
                    HMNotice(text: loadError, tone: .error)
                }
                if loading {
                    HStack(spacing: 8) {
                        ProgressView().tint(HMColor.accent)
                        Text("正在读取网页搜索设置…")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                    }
                    .padding(.vertical, 6)
                }

                HMSectionLabel(title: "网页搜索提供方")
                providerOptionsSection(.search)
                HMSectionLabel(title: "网页获取提供方")
                providerOptionsSection(.fetch)
                providerSaveSection

                HMSectionLabel(title: "自建搜索配置（SearXNG + TinyFish）")
                customConfigSection
                testSection
            }
        }
        .task { await load() }
        .onAppear { Task { await load() } }
        .confirmationDialog("清除 TinyFish Key？", isPresented: $showClearTinyFishConfirm, titleVisibility: .visible) {
            Button("清除 Key", role: .destructive) {
                Task { await clearTinyFish() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清空电脑插件中保存的 TinyFish API Key 与本机记录；之后需要重新填写才能使用 TinyFish 搜索和抓取。")
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        return Text(title)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(HMColor.textSecondary)
    }

    private func providerOptionsSection(_ kind: ProviderKind) -> some View {
        return providerOptionsRows(kind)
    }

    private func providerOptionsRows(_ kind: ProviderKind) -> some View {
        return providerOptionsContent(kind == .search ? Self.searchOptions : Self.fetchOptions,
                                      selection: kind == .search ? $selectedSearch : $selectedFetch)
    }

    private func providerOptionsContent(_ options: [ProviderOption], selection: Binding<String?>) -> some View {
        return VStack(spacing: 8) {
            ForEach(options) { option in
                let selected = selectionBinding.wrappedValue == option.id
                let disabled = option.id == "web-search-free" && !settings.pluginAvailable
                Button {
                    HMHaptics.select()
                    selectionBinding.wrappedValue = option.id
                    providerError = nil
                    providerSuccess = false
                    if option.id == "web-search-free" && !hasCustomConfig {
                        customError = "请先填写自建搜索配置（SearXNG 实例或 TinyFish API Key）。"
                    }
                } label: {
                    providerOptionRow(option, selected: selected, disabled: disabled)
                }
                .buttonStyle(.plain)
                .disabled(disabled)
                .accessibilityLabel("\(option.title)\(selected ? "，已选" : "")\(disabled ? "，内置搜索插件未加载" : "")")
            }
            if !settings.pluginAvailable {
                Text("内置搜索插件未加载，自建选项暂不可用；请更新 App。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HMColor.warning)
            }
        }
    }

    private func providerOptionRow(_ option: ProviderOption, selected: Bool, disabled: Bool) -> some View {
        return HStack(spacing: 11) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(selected ? HMColor.accent : HMColor.textTertiary)
            VStack(alignment: .leading, spacing: 2) {
                Text(option.title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(disabled ? HMColor.textTertiary : HMColor.textPrimary)
                    .lineLimit(1)
                Text(option.subtitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .hmCard(radius: 14, fill: selected ? HMColor.accentSoft : HMColor.surface, shadow: false)
        .contentShape(Rectangle())
    }

    private var providerSaveSection: some View {
        return VStack(alignment: .leading, spacing: 8) {
            if let providerError {
                HMNotice(text: providerError, tone: .error)
            }
            if providerSuccess {
                HMNotice(text: "搜索与抓取通道已保存，下次搜索生效。", tone: .success)
            }
            Button {
                saveProviders()
            } label: {
                HStack(spacing: 8) {
                    if savingProviders {
                        ProgressView().controlSize(.small).tint(HMColor.brandOn)
                    }
                    Text(savingProviders ? "正在保存…" : "保存搜索与抓取通道")
                        .font(.system(size: 14.5, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(HMButtonStyle(kind: .primary, height: 46, fullWidth: true))
            .disabled(savingProviders || (!selectedSearchInitialized && !selectedFetchInitialized))
            .accessibilityLabel("保存搜索与抓取通道")
        }
    }

    private var customConfigSection: some View {
        return VStack(alignment: .leading, spacing: 12) {
            if !settings.pluginAvailable {
                HMNotice(text: "内置搜索插件未加载，自建搜索配置暂不可保存或测试；请更新 App。", tone: .warning)
            }

            searxngSection
            tinyFishSection
            orderSection
            fetchToggleSection

            if let customError {
                HMNotice(text: customError, tone: .error)
            }
            if customSuccess {
                HMNotice(text: "自建搜索配置已保存，下次搜索生效。", tone: .success)
            }

            Button {
                saveCustomConfig()
            } label: {
                HStack(spacing: 8) {
                    if savingCustom {
                        ProgressView().controlSize(.small).tint(HMColor.brandOn)
                    }
                    Text(savingCustom ? "正在保存…" : "保存自建搜索配置")
                        .font(.system(size: 14.5, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(HMButtonStyle(kind: .primary, height: 46, fullWidth: true))
            .disabled(savingCustom || !settings.pluginAvailable)
            .accessibilityLabel("保存自建搜索配置")
        }
    }

    private var searxngSection: some View {
        return VStack(alignment: .leading, spacing: 6) {
            sectionHeader("SearXNG 实例地址（一行一个）")
            TextField("http://192.168.123.2:8888\nhttps://searx.example.com",
                      text: $searxngText,
                      axis: .vertical)
                .font(.system(size: 13, weight: .regular, design: .monospaced))
                .lineLimit(3...8)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
                .disabled(savingCustom)
                .accessibilityLabel("SearXNG 实例地址，一行一个")
            Text("按顺序尝试；SearXNG 需在 settings.yml 的 search.formats 启用 json（否则 403）。公网 HTTPS 域名排前，局域网 IP 可作备用；仅用于搜索，不负责 web_fetch。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var tinyFishSection: some View {
        return VStack(alignment: .leading, spacing: 6) {
            sectionHeader("TinyFish API Key")
            Group {
                if settings.hasTinyFishKey {
                    SecureField("已保存（留空则保持不变）", text: $tinyfishInput)
                } else {
                    SecureField("粘贴 TinyFish API Key", text: $tinyfishInput)
                }
            }
            .font(.system(size: 14))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .textContentType(.password)
            .textFieldStyle(.roundedBorder)
            .disabled(savingCustom || clearingTinyFish)
            .accessibilityLabel("TinyFish API Key")
            HStack(spacing: 10) {
                if settings.hasTinyFishKey {
                    Text("已保存（留空则保持不变）")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(HMColor.success)
                }
                Spacer(minLength: 0)
                if settings.hasTinyFishKey {
                    Button {
                        HMHaptics.tap()
                        showClearTinyFishConfirm = true
                    } label: {
                        Text("清除 Key")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(HMColor.danger)
                    }
                    .buttonStyle(.plain)
                    .disabled(clearingTinyFish || savingCustom)
                }
            }
            Text("仅在你输入新 Key 时写入；留空不回显、不覆盖已保存 Key。TinyFish 负责兜底搜索与抓取。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var orderSection: some View {
        return VStack(alignment: .leading, spacing: 6) {
            sectionHeader("引擎优先级")
            HStack(spacing: 8) {
                orderButton("SearXNG 优先 → TinyFish 兜底", selected: searxngFirst) {
                    searxngFirst = true
                }
                orderButton("TinyFish 优先 → SearXNG 兜底", selected: !searxngFirst) {
                    searxngFirst = false
                }
            }
        }
    }

    private func orderButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        return Button {
            HMHaptics.select()
            action()
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(selected ? HMColor.onInk : HMColor.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 40)
                .padding(.horizontal, 8)
                .background(selected ? HMColor.accent : HMColor.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? Color.clear : HMColor.hairline, lineWidth: 0.8))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)\(selected ? "，已选" : "")")
    }

    private var fetchToggleSection: some View {
        return VStack(alignment: .leading, spacing: 4) {
            Toggle("启用网页抓取（web_fetch）", isOn: $enableFetch)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(HMColor.textPrimary)
                .disabled(savingCustom)
            Text("关闭后 web_search 仍可用，web_fetch 会返回明确错误；TinyFish 负责抓取，SearXNG 只搜索。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var testSection: some View {
        return VStack(alignment: .leading, spacing: 8) {
            HMSectionLabel(title: "测试连接")
            HStack(spacing: 8) {
                testButton("测试 SearXNG", engine: "searxng")
                testButton("测试 TinyFish", engine: "tinyfish")
            }
            Text("SearXNG 测试对每个实例做一次搜索；TinyFish 测试每次会消耗一次免费额度。测试不会自动保存配置。")
                .font(.system(size: 11.5))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            if let testError {
                HMNotice(text: testError, tone: .error)
            }
            if let report = testReport {
                testReportView(report)
            }
        }
    }

    private func testButton(_ title: String, engine: String) -> some View {
        return testButtonEnabled(title, engine: engine)
    }

    private func testButtonEnabled(_ title: String, engine: String) -> some View {
        return testButtonContent(title, engine: engine,
                                 enabled: testButtonIsEnabled(engine))
    }

    private func testButtonIsEnabled(_ engine: String) -> Bool {
        guard testingEngine == nil else { return false }
        if engine == "searxng" { return !parsedSearxngURLs.isEmpty }
        return !tinyfishInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || settings.hasTinyFishKey
    }

    private func testButtonContent(_ title: String, engine: String, enabled: Bool) -> some View {
        return Button {
            runTest(engine: engine)
        } label: {
            HStack(spacing: 6) {
                if testingEngine == engine {
                    ProgressView().controlSize(.small)
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(HMButtonStyle(kind: .secondary, height: 40, fullWidth: true))
        .disabled(!enabled)
        .accessibilityLabel(title)
    }

    private func testReportView(_ report: ChatStore.WebSearchKeyTestReport) -> some View {
        return VStack(alignment: .leading, spacing: 6) {
            Text(report.results.isEmpty ? "未返回测试明细" : "测试结果（\(report.results.count) 项）")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
            ForEach(report.results) { row in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: row.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(row.ok ? HMColor.success : HMColor.danger)
                        Text(row.key.isEmpty ? "默认 Key" : row.key)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(HMColor.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let ms = row.ms {
                            Text("\(ms) ms")
                                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(HMColor.textTertiary)
                        }
                    }
                    if let results = row.results {
                        Text("命中 \(results) 条结果")
                            .font(.system(size: 11.5))
                            .foregroundStyle(HMColor.textSecondary)
                    }
                    if let error = row.error, !error.isEmpty {
                        Text(error)
                            .font(.system(size: 11.5))
                            .foregroundStyle(HMColor.danger)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .hmCard(radius: 12, fill: HMColor.surface, shadow: false)
            }
        }
    }

    private var hasCustomConfig: Bool {
        !parsedSearxngURLs.isEmpty || settings.hasTinyFishKey
            || !tinyfishInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var parsedSearxngURLs: [String] {
        searxngText.split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        loadError = nil
        let loaded = await chat.loadWebSearchSettings()
        settings = loaded
        if !selectedSearchInitialized {
            selectedSearch = loaded.searchProvider
            selectedSearchInitialized = true
        }
        if !selectedFetchInitialized {
            selectedFetch = loaded.fetchProvider
            selectedFetchInitialized = true
        }
        searxngText = loaded.searxngURLs
        searxngFirst = loaded.searxngFirst
        enableFetch = loaded.enableFetch
        tinyfishInput = ""
        loading = false
    }

    private func saveProviders() {
        guard !savingProviders else { return }
        savingProviders = true
        providerError = nil
        providerSuccess = false
        let search = selectedSearch
        let fetch = selectedFetch
        Task {
            defer { savingProviders = false }
            do {
                try await chat.saveWebProviders(searchProvider: search, fetchProvider: fetch)
                await load()
                HMHaptics.success()
                providerSuccess = true
            } catch {
                HMHaptics.error()
                providerError = error.localizedDescription
            }
        }
    }

    private func saveCustomConfig() {
        guard !savingCustom, settings.pluginAvailable else { return }
        savingCustom = true
        customError = nil
        customSuccess = false
        let urls = parsedSearxngURLs.joined(separator: "\n")
        let enteredKey = tinyfishInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let order = searxngFirst ? ["searxng", "tinyfish"] : ["tinyfish", "searxng"]
        Task {
            defer { savingCustom = false }
            do {
                try await chat.saveWebSearchFreeConfig(searxngURLs: urls,
                                                       tinyfishKey: enteredKey.isEmpty ? nil : enteredKey,
                                                       providerOrder: order,
                                                       enableFetch: enableFetch)
                await load()
                HMHaptics.success()
                customSuccess = true
            } catch {
                HMHaptics.error()
                customError = error.localizedDescription
            }
        }
    }

    private func clearTinyFish() {
        guard !clearingTinyFish else { return }
        clearingTinyFish = true
        customError = nil
        Task {
            defer { clearingTinyFish = false }
            do {
                try await chat.clearTinyFishKey()
                await load()
                HMHaptics.success()
                customSuccess = true
            } catch {
                HMHaptics.error()
                customError = error.localizedDescription
            }
        }
    }

    private func runTest(engine: String) {
        guard testingEngine == nil else { return }
        testingEngine = engine
        testError = nil
        testReport = nil
        let keys: [String]?
        if engine == "searxng" {
            keys = parsedSearxngURLs
        } else {
            let entered = tinyfishInput.trimmingCharacters(in: .whitespacesAndNewlines)
            keys = entered.isEmpty ? nil : [entered]
        }
        Task {
            defer { testingEngine = nil }
            do {
                testReport = try await chat.testWebSearchKeys(engine: engine, keys: keys)
                HMHaptics.success()
            } catch {
                HMHaptics.error()
                testError = error.localizedDescription
            }
        }
    }
}
