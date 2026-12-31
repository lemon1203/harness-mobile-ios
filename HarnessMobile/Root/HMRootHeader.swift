import Combine
import SwiftUI
import UIKit

/// 根级搜索状态：标题行（搜索圆/展开胶囊/取消圆）与内容/底部显隐共享，避免敲字重建聊天根页。
@MainActor
final class HMRootSearchState: ObservableObject {
    @Published var query = "" {
        didSet {
            guard query != oldValue else { return }
            queryGeneration &+= 1
            // 带 # 标签筛选时只走本地精确筛选，不清旧 searchIDs；其余输入变化立即失效旧服务端结果。
            if !SessionSearchQuery(rawQuery: query).hasTagFilter, searchIDs != nil {
                searchIDs = nil
            }
        }
    }
    @Published var searchIDs: Set<String>?
    @Published var expanded = false
    @Published var focused = false
    private(set) var queryGeneration = 0

    /// 仅当查询未再变化时写入服务端全文搜索结果，避免旧异步结果收窄新查询。
    func applySearchIDs(_ ids: Set<String>, for submittedQuery: String, generation: Int) {
        guard generation == queryGeneration, query == submittedQuery else { return }
        searchIDs = ids
    }

    func reset() {
        queryGeneration &+= 1
        if !query.isEmpty {
            query = ""
        }
        searchIDs = nil
        expanded = false
        focused = false
    }
}

/// 统一根顶部：标题 + 44pt 玻璃搜索圆（展开为玻璃搜索胶囊 + 取消圆，OpenCode DrawerSearchPill 口径）
/// + 本机/已配对电脑数据源行。
struct HMRootHeaderView: View {
    @ObservedObject var chat: ConversationStore
    @ObservedObject var registry: ConnectionRegistry
    @Binding var selectedSource: HMRootSource
    @ObservedObject var search: HMRootSearchState

    let onOpenLines: (UUID) -> Void
    var onRetryLocal: () -> Void = {}

    @Namespace private var searchGlass
    @FocusState private var searchFieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var renameTarget: ConnectionProfile?
    @State private var renameText = ""
    @State private var deleteTarget: ConnectionProfile?
    @State private var repairProfileID: UUID?

    /// 未选中数据源行：86% primary（Increase Contrast 时 100%）。
    private var quietPrimaryOpacity: Double {
        contrast == .increased ? 1 : 0.86
    }

    private var searchAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.85)
    }

    var body: some View {
        VStack(spacing: 0) {
            rootSearchRow

            localSourceRow

            ForEach(registry.profiles) { profile in
                remoteSourceRow(profile)
            }

            Divider()
                .background(HMColor.hairline)
                .padding(.horizontal, 16)
                .padding(.top, 6)
        }
        .alert("重命名电脑", isPresented: Binding(get: { renameTarget != nil },
                                                set: { if !$0 { renameTarget = nil } })) {
            TextField("电脑名称", text: $renameText)
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("保存") {
                if let target = renameTarget { registry.rename(profileID: target.id, to: renameText) }
                renameTarget = nil
            }
        }
        .alert("删除电脑档案？", isPresented: Binding(get: { deleteTarget != nil },
                                                   set: { if !$0 { deleteTarget = nil } })) {
            Button("取消", role: .cancel) { deleteTarget = nil }
            Button("删除", role: .destructive) {
                guard let target = deleteTarget else { return }
                deleteTarget = nil
                if selectedSource == .remote(profileID: target.id) { selectedSource = .local }
                registry.remove(profileID: target.id)
            }
        } message: {
            Text("会删除本机保存的该电脑档案与凭据，不影响电脑上的会话。")
        }
        .sheet(isPresented: Binding(get: { repairProfileID != nil },
                                   set: { if !$0 { repairProfileID = nil } })) {
            if let repairProfileID {
                AIHubPairingSheet(registry: registry, repairProfileID: repairProfileID)
            }
        }
    }

    // MARK: - 标题行 + 玻璃搜索

    private var rootSearchRow: some View {
        HStack(spacing: 8) {
            if !search.expanded {
                Text("Harness Mobile")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1)
                    // 标题优先拿足理想宽度；折叠态搜索玻璃容器只占自身 44pt，不再把标题挤成 "Harness M..."。
                    .layoutPriority(1)
                Spacer(minLength: 8)
            }
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 8) {
                    searchPill
                    if search.expanded {
                        searchCancelButton
                    }
                }
                .frame(maxWidth: .infinity, alignment: search.expanded ? .leading : .trailing)
            }
            // 折叠态让玻璃圆按内容取宽（44pt），把剩余宽度留给标题与 Spacer；展开态仍撑满供输入框使用。
            .fixedSize(horizontal: !search.expanded, vertical: false)
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .task(id: search.expanded) { @MainActor in
            guard search.expanded else {
                searchFieldFocused = false
                if search.focused { search.focused = false }
                return
            }
            searchFieldFocused = true
            if !search.focused { search.focused = true }
            await Task.yield()
            guard !Task.isCancelled, search.expanded else { return }
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, search.expanded, !searchFieldFocused else { return }
            searchFieldFocused = true
            if !search.focused { search.focused = true }
        }
        .onChange(of: searchFieldFocused) { _, focused in
            if search.focused != focused { search.focused = focused }
        }
    }

    private var searchPill: some View {
        HStack(spacing: 0) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(search.expanded ? HMColor.textTertiary : HMColor.textPrimary)
                .frame(width: 20, height: 44)
                .padding(.leading, search.expanded ? 14 : 12)
                .padding(.trailing, search.expanded ? 8 : 12)
                .accessibilityHidden(true)
            if search.expanded {
                TextField("", text: $search.query)
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(HMColor.textPrimary)
                    .tint(HMColor.accent)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($searchFieldFocused)
                    .onSubmit { submitSearch() }
                    .padding(.trailing, 14)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("搜索会话")
                    .transition(.opacity)
            }
        }
        .frame(height: 44)
        .frame(maxWidth: search.expanded ? .infinity : nil, alignment: .leading)
        .clipShape(Capsule())
        .glassEffect(.regular.interactive(), in: .capsule)
        .glassEffectID("rootSearchPill", in: searchGlass)
        .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
        .contentShape(Capsule())
        .onTapGesture {
            if !search.expanded { beginSearch() }
        }
        .accessibilityElement(children: search.expanded ? .contain : .ignore)
        .accessibilityLabel("搜索会话")
        .accessibilityAddTraits(search.expanded ? AccessibilityTraits() : .isButton)
        .accessibilityAction { if !search.expanded { beginSearch() } }
    }

    private var searchCancelButton: some View {
        Button {
            endSearch()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(HMColor.textPrimary)
                .frame(width: 20, height: 20)
                .padding(12)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .glassEffectID("rootSearchCancel", in: searchGlass)
        .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
        .accessibilityLabel("关闭搜索")
    }

    @MainActor
    private func beginSearch() {
        HMHaptics.tap()
        withAnimation(searchAnimation) { search.expanded = true }
        searchFieldFocused = true
        search.focused = true
    }

    @MainActor
    private func endSearch() {
        HMHaptics.tap()
        searchFieldFocused = false
        search.focused = false
        search.query = ""
        search.searchIDs = nil
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        withAnimation(searchAnimation) { search.expanded = false }
    }

    @MainActor
    private func submitSearch() {
        HMHaptics.tap()
        guard case .local = selectedSource else { return }
        let text = search.query
        let parsed = SessionSearchQuery(rawQuery: text)
        // 有 # 标签筛选时只做本地标签/标题过滤：不发服务端全文搜索，也不清旧 searchIDs。
        guard !parsed.hasTagFilter else { return }
        guard !parsed.isEmpty else {
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                search.searchIDs = nil
            }
            return
        }
        let generation = search.queryGeneration
        Task { @MainActor in
            let ids = Set(await chat.searchSessions(text))
            search.applySearchIDs(ids, for: text, generation: generation)
        }
    }

    private var localFailureText: String? {
        guard !chat.isReady else { return nil }
        let trimmed = chat.errorText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private func localAccessibilityLabel(failure: String?) -> String {
        if chat.isReady { return "本机，运行中" }
        if let failure { return "本机，异常：\(failure)" }
        return "本机，启动中"
    }

    @ViewBuilder
    private var localSourceRow: some View {
        let selected = selectedSource == .local
        let failure = localFailureText
        HStack(spacing: 0) {
            Button {
                HMHaptics.select()
                selectedSource = .local
            } label: {
                HStack(spacing: 10) {
                    HMSettingsIconTile(symbol: "laptopcomputer",
                                       color: HMIconPalette.blue,
                                       size: 30,
                                       iconSize: 15,
                                       cornerRadius: 8)
                    Text("本机")
                        .font(.system(size: 17, weight: selected ? .semibold : .regular))
                        .foregroundStyle(HMColor.textPrimary.opacity(selected ? 1 : quietPrimaryOpacity))
                    Spacer(minLength: 6)
                    // 尾部状态：就绪=运行中（绿）；未就绪无错误=启动中（secondary）；未就绪有错误=异常（红）；
                    // 真实错误文本保留在 accessibilityLabel 与「重试」按钮的 hint 中，不再挤在行尾。
                    if chat.isReady {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(HMColor.success)
                                .frame(width: 6, height: 6)
                            Text("运行中")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(HMColor.success)
                        }
                        .lineLimit(1)
                    } else {
                        Text(failure == nil ? "启动中" : "异常")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(failure == nil ? HMColor.textSecondary : HMColor.danger)
                            .lineLimit(1)
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 4)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(localAccessibilityLabel(failure: failure))
            .accessibilityHint(failure ?? "")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)

            // 与远程行独立 44pt › 按钮等宽的尾部状态列：就绪时以透明占位保留宽度，
            // 未就绪时把「重试」按钮放进该槽，使「运行中/启动中/异常」右缘与远程「10 ms」右缘对齐。
            localSourceTrailing(failure)
        }
        .background(selected ? HMColor.surfaceMuted : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 10)
    }

    /// 本机数据源行的尾部状态列：宽度恒为 44pt（与远程 chevron 等宽），保证状态文字右缘两端对齐。
    @ViewBuilder
    private func localSourceTrailing(_ failure: String?) -> some View {
        if chat.isReady {
            // 就绪时不渲染可点击控件，仅用透明占位占用尾部槽，避免抢整行点选。
            Color.clear
                .frame(width: 44, height: 44)
        } else {
            Button {
                HMHaptics.tap()
                onRetryLocal()
            } label: {
                Text("重试")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.accent)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("重试连接本机引擎")
            .accessibilityHint(failure ?? "重新连接本机引擎，不重启 Node")
        }
    }

    @ViewBuilder
    private func remoteSourceRow(_ profile: ConnectionProfile) -> some View {
        let state = registry.state(for: profile.id)
        let selected = selectedSource == .remote(profileID: profile.id)
        HStack(spacing: 0) {
            Button {
                HMHaptics.select()
                selectedSource = .remote(profileID: profile.id)
            } label: {
                HStack(spacing: 10) {
                    HMSettingsIconTile(symbol: "desktopcomputer",
                                       color: HMIconPalette.indigo,
                                       size: 30,
                                       iconSize: 15,
                                       cornerRadius: 8)
                    Text(profile.name)
                        .font(.system(size: 17, weight: selected ? .semibold : .regular))
                        .foregroundStyle(HMColor.textPrimary.opacity(selected ? 1 : quietPrimaryOpacity))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    remoteTrailing(state)
                }
                .padding(.leading, 12)
                .padding(.trailing, 4)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(profile.name)，\(remoteStatusText(state))")

            Button {
                HMHaptics.tap()
                onOpenLines(profile.id)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(profile.name) 网络线路")
        }
        .background(selected ? HMColor.surfaceMuted : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 10)
        .contextMenu {
            Button {
                renameTarget = profile
                renameText = profile.name
            } label: {
                Label("重命名电脑", systemImage: "pencil")
            }
            Button {
                repairProfileID = profile.id
            } label: {
                Label("重新配对", systemImage: "qrcode.viewfinder")
            }
            Button(role: .destructive) {
                deleteTarget = profile
            } label: {
                Label("删除电脑", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func remoteTrailing(_ state: RemoteConnectionState) -> some View {
        if state.needsRepair || state.status == .unpaired {
            Text("需重新配对")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(HMColor.warning)
        } else if state.status == .online {
            if !state.isAutoSelecting, let ms = state.rollingLatencyMS {
                Text("\(ms) ms")
                    .font(Font.system(size: 14, weight: .medium).monospacedDigit())
                    .foregroundStyle(latencyColor(for: ms))
                    .accessibilityLabel("线路延迟 \(ms) 毫秒")
            }
        } else {
            Text(remoteStatusText(state))
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(state.status == .offline ? HMColor.warning : HMColor.textSecondary)
        }
    }

    /// 根页在线延迟分档着色（仅根页数据源行；线路页不动）：≤80ms 绿、80–200ms 橙、>200ms 红。
    private func latencyColor(for milliseconds: Int) -> Color {
        if milliseconds <= 80 { return HMColor.success }
        if milliseconds <= 200 { return HMColor.warning }
        return HMColor.danger
    }

    private func remoteStatusText(_ state: RemoteConnectionState) -> String {
        if state.needsRepair || state.status == .unpaired { return "需重新配对" }
        switch state.status {
        case .online: return "在线"
        case .connecting: return "连接中"
        case .offline: return "离线"
        case .disconnected: return "未连接"
        case .unpaired: return "需重新配对"
        }
    }
}
