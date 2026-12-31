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
        ProviderOption(id: "web-search-free", title: "自建搜索（SearXNG + API 引擎）", subtitle: "手机内置 · 按优先级自动轮换/兜底"),
    ]

    private static let fetchOptions: [ProviderOption] = [
        ProviderOption(id: "http", title: "本机直接获取", subtitle: "官方本地抓取 · 免费，不渲染 JS"),
        ProviderOption(id: "deepseek-fetch-api", title: "DeepSeek Fetch API", subtitle: "官方 · 按官方计费"),
        ProviderOption(id: "web-search-free", title: "自建插件抓取", subtitle: "TinyFish / Keenable / AnySearch 抓取 + 回退；SearXNG、Baidu Qianfan 仅搜索"),
    ]

    static func providerLabel(for id: String?, kind: ProviderKind) -> String {
        guard let id else { return "默认（官方）" }
        let options = kind == .search ? searchOptions : fetchOptions
        return options.first(where: { $0.id == id })?.title ?? "自定义（\(id)）"
    }

    @ObservedObject var chat: ConversationStore
    @State private var settings = ConversationStore.WebSearchSettings()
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
    @State private var apiKeyInputs: [String: String] = [:]
    @State private var engineOrder: [String] = WebSearchEngineSpecs.defaultOrder
    @State private var enableFetch = true
    @State private var savingCustom = false
    @State private var customError: String?
    @State private var customSuccess = false
    @State private var engineToClear: String?

    @State private var testingEngine: String?
    @State private var testError: String?
    @State private var testReport: ConversationStore.WebSearchKeyTestReport?

    var body: some View {
        SettingsDetailScaffold(title: "网页搜索与获取") {
            VStack(alignment: .leading, spacing: HMSettingsTokens.sectionSpacing) {
                HMNotice(text: "仅影响手机本机 Agent；远程电脑使用电脑上的搜索配置。", tone: .info, icon: "iphone")
                if let loadError { HMNotice(text: loadError, tone: .error) }
                if loading { loadingSettingsRow }

                HMSettingsGroup(header: "网页搜索提供方") {
                    providerOptionsSection(.search)
                }
                HMSettingsGroup(header: "网页获取提供方") {
                    providerOptionsSection(.fetch)
                    HMSettingsDivider(inset: .control)
                    providerSaveSection
                }
                HMSettingsGroup(header: "自建搜索配置（SearXNG + API 引擎）") {
                    customConfigSection
                }
                HMSettingsGroup(header: "测试连接") {
                    testSection
                }
            }
        }
        .task { await load() }
        .onAppear { Task { await load() } }
        .confirmationDialog(clearDialogTitle,
                            isPresented: Binding(get: { engineToClear != nil }, set: { if !$0 { engineToClear = nil } }),
                            titleVisibility: .visible) {
            Button("清除 Key", role: .destructive) {
                if let engine = engineToClear { clearEngineKey(engine) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(clearDialogMessage)
        }
    }

    private var loadingSettingsRow: some View {
        return HStack(spacing: 8) {
            ProgressView().tint(HMColor.accent)
            Text("正在读取网页搜索设置…")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
        }
        .padding(.vertical, 6)
    }

    private var clearDialogTitle: String {
        guard let engine = engineToClear else { return "清除 Key？" }
        return "清除 \(WebSearchEngineSpecs.title(for: engine)) Key？"
    }

    private var clearDialogMessage: String {
        guard let engine = engineToClear else { return "" }
        return "将清空电脑插件中保存的 \(WebSearchEngineSpecs.title(for: engine)) API Key 与本机记录；之后需要重新填写才能使用该引擎。SearXNG 实例地址请直接清空地址并保存。"
    }

    private func sectionHeader(_ title: String) -> some View {
        return Text(title)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(HMColor.textSecondary)
            .padding(.horizontal, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func providerOptionsSection(_ kind: ProviderKind) -> some View {
        return providerOptionsContent(
            kind == .search ? Self.searchOptions : Self.fetchOptions,
            selection: kind == .search ? $selectedSearch : $selectedFetch
        )
    }

    private func providerOptionsContent(_ options: [ProviderOption], selection: Binding<String?>) -> some View {
        return VStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                providerOptionRow(option,
                                  selected: selection.wrappedValue == option.id,
                                  disabled: option.id == "web-search-free" && !settings.pluginAvailable) {
                    HMHaptics.select()
                    selection.wrappedValue = option.id
                    providerError = nil
                    providerSuccess = false
                    if option.id == "web-search-free" && !hasCustomConfig {
                        customError = "请先填写至少一个自建引擎的 Key 或 SearXNG 实例地址。"
                    }
                }
                if index < options.count - 1 {
                    // 选项行文字起点为 46pt（14 内边距 + 22 图标列 + 10 间距），分隔线与之对齐。
                    HMSettingsDivider(inset: .row)
                }
            }
            if !settings.pluginAvailable {
                Text("内置搜索插件未加载，自建选项暂不可用；请更新 App。")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(HMColor.warning)
                    .padding(.horizontal, HMSettingsTokens.horizontalPadding)
                    .padding(.vertical, 8)
            }
        }
    }

    private func providerOptionRow(_ option: ProviderOption,
                                   selected: Bool,
                                   disabled: Bool,
                                   action: @escaping () -> Void) -> some View {
        return Button(action: action) {
            HMSettingsOptionRow(
                title: option.title,
                detail: option.subtitle,
                isSelected: selected,
                customIcon: AnyView(
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(selected ? HMColor.accent : HMColor.textTertiary)
                ),
                detailWraps: true,
                showsTrailingCheckmark: false
            )
            .opacity(disabled ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel("\(option.title)\(selected ? "，已选" : "")\(disabled ? "，内置搜索插件未加载" : "")")
    }

    private var providerSaveSection: some View {
        return VStack(alignment: .leading, spacing: 10) {
            if let providerError {
                HMSettingsStatusNotice(text: providerError, tone: .error)
            }
            if providerSuccess {
                HMSettingsStatusNotice(text: "搜索与抓取通道已保存，下次搜索生效。", tone: .success)
            }
            Button { saveProviders() } label: {
                HStack(spacing: 8) {
                    if savingProviders { ProgressView().controlSize(.small).tint(HMColor.brandOn) }
                    Text(savingProviders ? "正在保存…" : "保存搜索与抓取通道")
                        .font(.system(size: 15, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(HMButtonStyle(kind: .primary, height: 46, fullWidth: true))
            .disabled(savingProviders || (!selectedSearchInitialized && !selectedFetchInitialized))
            .accessibilityLabel("保存搜索与抓取通道")
        }
        .padding(.horizontal, HMSettingsTokens.horizontalPadding)
        .padding(.vertical, 11)
    }

    private var customConfigSection: some View {
        return VStack(alignment: .leading, spacing: 12) {
            if !settings.pluginAvailable {
                HMNotice(text: "内置搜索插件未加载，自建搜索配置暂不可保存或测试；请更新 App。", tone: .warning)
            }
            engineOrderSection
            sectionHeader("各引擎配置")
            VStack(alignment: .leading, spacing: 10) {
                ForEach(WebSearchEngineSpecs.all) { spec in
                    engineConfigCard(spec)
                }
            }
            fetchToggleSection
            if let customError { HMSettingsStatusNotice(text: customError, tone: .error) }
            if customSuccess { HMSettingsStatusNotice(text: "自建搜索配置已保存，下次搜索生效。", tone: .success) }
            Button { saveCustomConfig() } label: {
                HStack(spacing: 8) {
                    if savingCustom { ProgressView().controlSize(.small).tint(HMColor.brandOn) }
                    Text(savingCustom ? "正在保存…" : "保存自建搜索配置")
                        .font(.system(size: 15, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(HMButtonStyle(kind: .primary, height: 46, fullWidth: true))
            .disabled(savingCustom || !settings.pluginAvailable)
            .accessibilityLabel("保存自建搜索配置")
        }
        .padding(.horizontal, HMSettingsTokens.horizontalPadding)
        .padding(.vertical, 11)
    }

    private var engineOrderSection: some View {
        return VStack(alignment: .leading, spacing: 6) {
            sectionHeader("引擎优先级")
            VStack(spacing: 8) {
                ForEach(engineOrder, id: \.self) { engine in
                    let index = engineOrder.firstIndex(of: engine) ?? 0
                    engineOrderRow(index: index, engine: engine)
                }
            }
            Text("从上到下依次尝试；未填写的引擎会被跳过，前面的失败或额度用尽时自动落到下一个可用引擎。")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func engineOrderRow(index: Int, engine: String) -> some View {
        let spec = WebSearchEngineSpecs.spec(engine)
        let configured = settings.isEngineConfigured(engine: engine)
        return HStack(spacing: 8) {
            Text("#\(index + 1)")
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundStyle(HMColor.textSecondary)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(spec?.title ?? engine)
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(1)
                    capabilityBadge(spec?.supportsFetch ?? false)
                }
                Text(configured ? "已配置" : "未配置")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(configured ? HMColor.success : HMColor.textSecondary)
            }
            Spacer(minLength: 4)
            orderMoveButton(systemName: "chevron.up", enabled: index > 0 && !savingCustom,
                            label: "上移 \(spec?.title ?? engine)") {
                moveEngine(engine, by: -1)
            }
            orderMoveButton(systemName: "chevron.down", enabled: index < engineOrder.count - 1 && !savingCustom,
                            label: "下移 \(spec?.title ?? engine)") {
                moveEngine(engine, by: 1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        // 与 searxngCard/apiKeyCard 一致：外层 surface 分组容器上用 surfaceMuted，浅/深色下边界可辨。
        .hmCard(radius: HMMetrics.radiusM, fill: HMColor.surfaceMuted, shadow: false)
    }

    private func orderMoveButton(systemName: String, enabled: Bool, label: String, action: @escaping () -> Void) -> some View {
        return Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(enabled ? HMColor.accent : HMColor.textTertiary)
                .frame(width: 30, height: 30)
                .background(HMColor.accentSoft.opacity(enabled ? 1 : 0.4), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func engineConfigCard(_ spec: WebSearchEngineSpecs.Spec) -> some View {
        if spec.id == "searxng" {
            searxngCard(spec)
        } else {
            apiKeyCard(spec)
        }
    }

    private func capabilityBadge(_ supportsFetch: Bool) -> some View {
        return Text(supportsFetch ? "搜索 · 抓取" : "仅搜索")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(supportsFetch ? HMColor.accent : HMColor.textSecondary)
            .padding(.horizontal, 7)
            .frame(height: 22)
            // 「仅搜索」用 canvas：所在内层卡/优先级行均为 surfaceMuted，避免徽标底色与卡底色同色不可辨。
            .background((supportsFetch ? HMColor.accentSoft : HMColor.canvas), in: Capsule())
    }

    private func searxngCard(_ spec: WebSearchEngineSpecs.Spec) -> some View {
        return VStack(alignment: .leading, spacing: 6) {
            engineCardHeader(spec)
            TextField("http://192.168.123.2:8888\nhttps://searx.example.com",
                      text: $searxngText,
                      axis: .vertical)
                .font(.system(size: 16, weight: .regular, design: .monospaced))
                .lineLimit(3...8)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(10)
                .background(HMColor.field, in: RoundedRectangle(cornerRadius: HMMetrics.radiusS, style: .continuous))
                .disabled(savingCustom)
                .accessibilityLabel("SearXNG 实例地址，一行一个")
            Text("按顺序尝试；SearXNG 需在 settings.yml 的 search.formats 启用 json（否则 403）。公网 HTTPS 域名排前，局域网 IP 可作备用；仅用于搜索，不负责 web_fetch。清空地址并保存即可移除。")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        // 内层卡用 surfaceMuted：与外部 surface 分组容器、内部 field 输入框形成可辨的三层层次。
        .hmCard(radius: HMMetrics.radiusM, fill: HMColor.surfaceMuted, shadow: false)
    }

    @ViewBuilder
    private func apiKeyCard(_ spec: WebSearchEngineSpecs.Spec) -> some View {
        let configured = settings.isEngineConfigured(engine: spec.id)
        let keyBinding = Binding<String>(
            get: { apiKeyInputs[spec.id] ?? "" },
            set: { apiKeyInputs[spec.id] = $0 }
        )
        return VStack(alignment: .leading, spacing: 6) {
            engineCardHeader(spec)
            Group {
                if configured {
                    HMSettingsSecureField(placeholder: "已保存（留空则保持不变）", text: keyBinding)
                } else {
                    HMSettingsSecureField(placeholder: spec.keyPlaceholder, text: keyBinding)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .textContentType(.password)
            .disabled(savingCustom)
            .accessibilityLabel("\(spec.title) API Key")
            HStack(spacing: 10) {
                if configured {
                    Text("已保存（留空则保持不变）")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(HMColor.success)
                }
                Spacer(minLength: 0)
                if configured {
                    Button {
                        HMHaptics.tap()
                        engineToClear = spec.id
                    } label: {
                        Text("清除 Key")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(HMColor.danger)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(clearingKey || savingCustom)
                }
            }
            Text(spec.helper)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        // 同上：卡片 surfaceMuted，HMSettingsSecureField 内部保持 field 底色，浅/深色下边界可辨。
        .hmCard(radius: HMMetrics.radiusM, fill: HMColor.surfaceMuted, shadow: false)
    }

    private func engineCardHeader(_ spec: WebSearchEngineSpecs.Spec) -> some View {
        return HStack(spacing: 8) {
            Text(spec.title)
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .lineLimit(1)
            capabilityBadge(spec.supportsFetch)
            Spacer(minLength: 0)
        }
    }

    private var clearingKey: Bool { engineToClear != nil }

    private var fetchToggleSection: some View {
        return HMSettingsToggleRow(
            title: "启用网页抓取（web_fetch）",
            subtitle: "关闭后 web_search 仍可用，web_fetch 会返回明确错误；TinyFish / Keenable / AnySearch 支持抓取，SearXNG 与 Baidu Qianfan 仅搜索。",
            isOn: $enableFetch
        )
        // HMSettingsToggleRow 自带 14pt 水平内边距；抵消 customConfigSection 外层 14pt，避免开关行缩进变成 28pt。
        .padding(.horizontal, -HMSettingsTokens.horizontalPadding)
        .disabled(savingCustom)
    }

    private var testSection: some View {
        return VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(WebSearchEngineSpecs.all) { spec in
                    testButton(for: spec)
                }
            }
            Text("每种测试都会做一次搜索，可能消耗额度或触发限额；TinyFish 测试每次消耗一次免费额度。AnySearch / Keenable / Baidu Qianfan 以服务商额度为准。测试不会自动保存配置。")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            if let testError { HMSettingsStatusNotice(text: testError, tone: .error) }
            if let report = testReport { testReportView(report) }
        }
        .padding(.horizontal, HMSettingsTokens.horizontalPadding)
        .padding(.vertical, 11)
    }

    private func testButton(for spec: WebSearchEngineSpecs.Spec) -> some View {
        return testButtonContent(spec, enabled: testEngineEnabled(spec))
    }

    private func testEngineEnabled(_ spec: WebSearchEngineSpecs.Spec) -> Bool {
        guard testingEngine == nil else { return false }
        if spec.id == "searxng" { return !parsedSearxngURLs.isEmpty }
        let entered = apiKeyInputs[spec.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !entered.isEmpty || settings.isEngineConfigured(engine: spec.id)
    }

    private func testButtonContent(_ spec: WebSearchEngineSpecs.Spec, enabled: Bool) -> some View {
        return Button {
            runTest(engine: spec.id)
        } label: {
            HStack(spacing: 6) {
                if testingEngine == spec.id { ProgressView().controlSize(.small) }
                Text("测试 \(spec.title)")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(HMButtonStyle(kind: .secondary, height: 44, fullWidth: true))
        .disabled(!enabled)
        .accessibilityLabel("测试 \(spec.title)")
    }

    private func testReportView(_ report: ConversationStore.WebSearchKeyTestReport) -> some View {
        return VStack(alignment: .leading, spacing: 6) {
            Text(report.results.isEmpty ? "未返回测试明细" : "\(WebSearchEngineSpecs.title(for: report.engine)) 测试结果（\(report.results.count) 项）")
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
            ForEach(report.results) { row in
                testResultRow(row)
            }
        }
    }

    private func testResultRow(_ row: ConversationStore.WebSearchKeyTestResult) -> some View {
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: row.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(row.ok ? HMColor.success : HMColor.danger)
                Text(row.key.isEmpty ? "默认 Key" : row.key)
                    .font(.system(size: 14, weight: .medium, design: .monospaced))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let ms = row.ms {
                    Text("\(ms) ms")
                        .font(.system(size: 14, weight: .medium).monospacedDigit())
                        .foregroundStyle(HMColor.textSecondary)
                }
            }
            if let results = row.results {
                Text("命中 \(results) 条结果")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
            }
            if let error = row.error, !error.isEmpty {
                Text(error)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(HMColor.danger)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        // 外层测试分组容器为 surface，内层结果行改 surfaceMuted 与同文件其它内层卡保持同一层次。
        .hmCard(radius: HMMetrics.radiusM, fill: HMColor.surfaceMuted, shadow: false)
    }

    private var hasCustomConfig: Bool {
        if !parsedSearxngURLs.isEmpty || settings.configuredEngineCount > 0 { return true }
        return apiKeyInputs.values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var parsedSearxngURLs: [String] {
        return searxngText.split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func moveEngine(_ engine: String, by offset: Int) {
        guard let index = engineOrder.firstIndex(of: engine) else { return }
        let target = index + offset
        guard engineOrder.indices.contains(target) else { return }
        HMHaptics.select()
        engineOrder.move(fromOffsets: IndexSet(integer: index), toOffset: target < index ? target : target + 1)
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        loadError = nil
        let loaded = await chat.loadWebSearchSettings()
        settings = loaded
        engineOrder = WebSearchEngineSpecs.normalizedOrder(loaded.providerOrder)
        if !selectedSearchInitialized {
            selectedSearch = loaded.searchProvider
            selectedSearchInitialized = true
        }
        if !selectedFetchInitialized {
            selectedFetch = loaded.fetchProvider
            selectedFetchInitialized = true
        }
        searxngText = loaded.searxngURLs
        enableFetch = loaded.enableFetch
        apiKeyInputs = [:]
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
        var keys: [String: String] = [:]
        for spec in WebSearchEngineSpecs.all where spec.id != "searxng" {
            let value = apiKeyInputs[spec.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !value.isEmpty { keys[spec.id] = value }
        }
        let order = engineOrder
        let fetchEnabled = enableFetch
        Task {
            defer { savingCustom = false }
            do {
                try await chat.saveWebSearchFreeConfig(searxngURLs: urls,
                                                       apiKeys: keys,
                                                       providerOrder: order,
                                                       enableFetch: fetchEnabled)
                await load()
                HMHaptics.success()
                customSuccess = true
            } catch {
                HMHaptics.error()
                customError = error.localizedDescription
            }
        }
    }

    private func clearEngineKey(_ engine: String) {
        guard !clearingKey else { return }
        engineToClear = nil
        customError = nil
        Task {
            do {
                try await chat.clearWebSearchEngineKey(engine: engine)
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
            let entered = apiKeyInputs[engine]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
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
