import Combine
import Foundation
import SwiftUI

/// 只管 Sheet → store 解析 → UUID 交接；滚动与未加载消息仍由原时间线接管。
/// 两端的 store 各只有一套历史翻页状态，取消后的旧请求必须先跑完 defer，才能开始下一次。
@MainActor
final class HMTurnJumpCoordinator {
    private struct Request {
        let isCurrent: () -> Bool
        let resolve: () async throws -> UUID
        let onTarget: (UUID) -> Void
        let onError: (String) -> Void
    }

    private var pending: Request?
    private var waitingForRelease: Request?
    private var operation: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var serial = 0

    func stage(isCurrent: @escaping () -> Bool,
               resolve: @escaping () async throws -> UUID,
               onTarget: @escaping (UUID) -> Void,
               onError: @escaping (String) -> Void) {
        cancel()
        pending = Request(isCurrent: isCurrent, resolve: resolve, onTarget: onTarget, onError: onError)
    }

    func sheetDidDismiss() {
        guard let request = pending else { return }
        pending = nil
        guard request.isCurrent() else { return }
        // 只有已进入 store 的请求占锁。最多挂一个可替换的意图，不串联不可取消的 Task.value。
        if operation != nil {
            waitingForRelease = request
            armDeadline(for: request, after: .seconds(2))
        } else {
            start(request)
        }
    }

    private func start(_ request: Request) {
        let token = serial
        operation = Task { @MainActor [weak self] in
            defer { self?.finish(token) }
            guard !Task.isCancelled, self?.serial == token, request.isCurrent() else { return }
            do {
                let id = try await request.resolve()
                guard !Task.isCancelled, self?.serial == token, request.isCurrent() else { return }
                request.onTarget(id)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self?.serial == token, request.isCurrent() else { return }
                request.onError(error.localizedDescription)
            }
        }
        armDeadline(for: request, after: .seconds(45))
    }

    private func armDeadline(for request: Request, after delay: Duration) {
        deadline?.cancel()
        let token = serial
        deadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self, self.serial == token else { return }
            self.cancel()
            if request.isCurrent() { request.onError("加载历史超时，请稍后重试跳转。") }
        }
    }

    func cancel() {
        serial &+= 1
        pending = nil
        waitingForRelease = nil
        deadline?.cancel()
        deadline = nil
        operation?.cancel()
    }

    private func finish(_ token: Int) {
        // operation 只在本次 defer 释放后才可被替换；绝不触碰尚未 dismiss 的 pending。
        operation = nil
        guard serial == token || waitingForRelease != nil else { return }
        deadline?.cancel()
        deadline = nil
        guard let next = waitingForRelease else { return }
        waitingForRelease = nil
        if next.isCurrent() { start(next) }
    }
}

// MARK: - 轮次大纲（本机投影 / 远程只读接口共用）

/// 一轮对话的轻量索引：`turn`/`seq` 是 wire 值，不假定从 0 开始或有连续缺口；
/// 用户侧“第 N 轮”按完整大纲排序后的 1-based 序号计算，与 `turn + 1` 无关。
struct TurnOutlineEntry: Identifiable, Equatable, Hashable {
    let turn: Int
    let seq: Int
    let prompt: String
    let response: String

    var id: Int { turn }

    init(turn: Int, seq: Int, prompt: String = "", response: String = "") {
        self.turn = turn
        self.seq = seq
        self.prompt = prompt
        self.response = response
    }

    init?(json: JSONObject) {
        guard let turn = TurnOutlineJSON.int(json["turn"]),
              let seq = TurnOutlineJSON.int(json["seq"]),
              turn >= 0, seq >= 0 else { return nil }
        self.init(turn: turn,
                  seq: seq,
                  prompt: (json["prompt"] as? String) ?? "",
                  response: (json["response"] as? String) ?? "")
    }
}

enum TurnOutlineJSON {
    static func int(_ raw: Any?) -> Int? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let number = raw as? NSNumber {
            let double = number.doubleValue
            guard double.isFinite, double.rounded() == double,
                  double >= -9_223_372_036_854_775_808.0,
                  double < 9_223_372_036_854_775_808.0 else { return nil }
            return Int(double)
        }
        if let text = raw as? String {
            return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    static func bool(_ raw: Any?) -> Bool? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let value = raw as? Bool { return value }
        if let number = raw as? NSNumber { return number.boolValue }
        return nil
    }
}

struct TurnOutlineResponseError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// `GET /session/turn-outline` 一页响应（`available:false` 是旧宿主/暂无投影的正常空态，不是错误）。
struct TurnOutlinePage: Equatable {
    let available: Bool
    let total: Int
    let turns: [TurnOutlineEntry]
    let hasMore: Bool
    let nextCursor: Int?
    let asOfSeq: Int?

    static func parse(_ json: JSONObject) throws -> TurnOutlinePage {
        let available = TurnOutlineJSON.bool(json["available"]) ?? true
        let asOfSeq = TurnOutlineJSON.int(json["asOfSeq"])
        if !available {
            return TurnOutlinePage(available: false, total: 0, turns: [], hasMore: false,
                                   nextCursor: nil, asOfSeq: asOfSeq)
        }
        guard let rawTurns = json["turns"] as? [Any] else {
            throw TurnOutlineResponseError(message: "轮次列表响应缺少 turns 数组。")
        }
        var unique: [Int: TurnOutlineEntry] = [:]
        for raw in rawTurns {
            guard let dict = raw as? JSONObject,
                  let entry = TurnOutlineEntry(json: dict) else { continue }
            unique[entry.turn] = entry
        }
        let turns = unique.values.sorted { lhs, rhs in
            lhs.turn == rhs.turn ? lhs.seq < rhs.seq : lhs.turn < rhs.turn
        }
        let reportedTotal = TurnOutlineJSON.int(json["total"]) ?? turns.count
        return TurnOutlinePage(available: true,
                               total: max(reportedTotal, turns.count),
                               turns: turns,
                               hasMore: TurnOutlineJSON.bool(json["hasMore"]) ?? false,
                               nextCursor: TurnOutlineJSON.int(json["nextCursor"]),
                               asOfSeq: asOfSeq)
    }
}

/// 搜索口径：空→全部；纯数字→按完整大纲中的显示轮号精确匹配（第 1 张卡 = 第 1 轮）；
/// 其余→提问/回答不区分大小写子串。显示轮号由完整大纲排序后的 1-based 序号决定，与 wire turn 起点无关。
enum TurnOutlineQuery {
    struct Request: Equatable {
        let entries: [TurnOutlineEntry]
        let query: String

        /// 已排序去重的大纲下标就是稳定显示轮号减一；纯数字直取，文本仅扫描一次。
        func matchingIndices() async throws -> [Int] {
            if query.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(query) {
                return number > 0 && number <= entries.count ? [number - 1] : []
            }
            let lowered = query.lowercased()
            return try entries.indices.filter { index in
                try Task.checkCancellation()
                let entry = entries[index]
                return entry.prompt.lowercased().contains(lowered) || entry.response.lowercased().contains(lowered)
            }
        }
    }

    /// 空搜索直接借用完整数组，不复制摘要，也不在每个 LazyVStack 行里重建整张轮号字典。
    struct Rows: RandomAccessCollection {
        struct Element: Identifiable {
            let entry: TurnOutlineEntry
            let displayNumber: Int
            var id: Int { entry.turn }
        }

        let entries: [TurnOutlineEntry]
        let matches: [Int]?
        var startIndex: Int { 0 }
        var endIndex: Int { matches?.count ?? entries.count }
        subscript(position: Int) -> Element {
            let index = matches?[position] ?? position
            return Element(entry: entries[index], displayNumber: index + 1)
        }
    }

    static func previewText(_ raw: String) -> String {
        raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

extension Array where Element == TurnOutlineEntry {
    /// 当前轮次之后最近一条大纲（按 seq）作为本轮事件区间上界；没有则到事件窗口末尾。
    func nextSeq(after entry: TurnOutlineEntry) -> Int? {
        lazy.map(\.seq).filter { $0 > entry.seq }.min()
    }
}

// MARK: - 远程轮次只读加载（全量分页，本地搜索）

/// 远程 `/session/turn-outline` 只读加载器：一次打开按 cursor 连续拉完所有页；所有结果带 generation/session 校验，取消/切会话不污染。
@MainActor
final class RemoteTurnOutlineLoader: ObservableObject {
    private let profile: ConnectionProfile
    let sessionID: String
    private var client: AIHubDirectClient?
    private var generation = UUID()
    private var revision: Int?
    private var reusableUntil: ContinuousClock.Instant?

    @Published private(set) var turns: [TurnOutlineEntry] = []
    @Published private(set) var total = 0
    @Published private(set) var available = true
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var errorMessage: String?

    private static let pageLimit = 200

    init(profile: ConnectionProfile, sessionID: String) {
        self.profile = profile
        self.sessionID = sessionID
    }

    /// 只复用当前会话刚刚完整加载的同版大纲。生成、刷新或历史更新后不得展示上次结果。
    func prepareForPresentation(revision: Int?) {
        if let revision, revision == self.revision, hasLoaded,
           let reusableUntil, ContinuousClock().now < reusableUntil { return }
        cancel()
        self.revision = revision
        reusableUntil = nil
        hasLoaded = false
        errorMessage = nil
        turns = []
    }

    func cancel() {
        generation = UUID()
        isLoading = false
    }

    func load() async {
        guard !Task.isCancelled, !isLoading, !hasLoaded else { return }
        let token = UUID()
        generation = token
        let sid = sessionID
        isLoading = true
        hasLoaded = false
        errorMessage = nil
        turns = []
        total = 0
        available = true
        defer {
            if generation == token { isLoading = false }
        }

        do {
            let client = try makeClient()
            var cursor: Int?
            var seenCursors = Set<Int>()
            var collected: [Int: TurnOutlineEntry] = [:]
            var reportedTotal = 0
            var isAvailable = true
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(45))

            while true {
                try Task.checkCancellation()
                guard generation == token, sessionID == sid else { return }
                guard clock.now < deadline else {
                    throw TurnOutlineResponseError(message: "加载历史超时，请稍后重试跳转。")
                }
                let reply = try await client.sessionTurnOutline(sessionId: sid,
                                                                limit: Self.pageLimit,
                                                                cursor: cursor)
                try Task.checkCancellation()
                guard generation == token, sessionID == sid else { return }
                guard clock.now < deadline else {
                    throw TurnOutlineResponseError(message: "加载历史超时，请稍后重试跳转。")
                }
                let page = try TurnOutlinePage.parse(reply)
                if !page.available {
                    isAvailable = false
                    collected.removeAll()
                    reportedTotal = 0
                    break
                }
                for entry in page.turns { collected[entry.turn] = entry }
                reportedTotal = max(reportedTotal, page.total)
                guard page.hasMore else { break }
                // 游标是 turn 号不是 seq：只检验必须存在、与前页不同且未重复出现过。
                guard let next = page.nextCursor, next >= 0,
                      next != cursor, seenCursors.insert(next).inserted else {
                    throw TurnOutlineResponseError(message: "轮次分页位置没有向前推进，请重试。")
                }
                cursor = next
            }

            try Task.checkCancellation()
            guard generation == token, sessionID == sid else { return }
            let sorted = collected.values.sorted { lhs, rhs in
                lhs.turn == rhs.turn ? lhs.seq < rhs.seq : lhs.turn < rhs.turn
            }
            turns = sorted
            available = isAvailable
            total = isAvailable ? max(reportedTotal, sorted.count) : 0
            if isAvailable { reusableUntil = clock.now.advanced(by: .seconds(15)) }
            hasLoaded = true
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, generation == token, sessionID == sid else { return }
            if let hub = error as? AIHubDirectError,
               case .http(let status, _, _, _) = hub, status == 404 {
                // 旧宿主无该只读路由/无投影：按空态处理，不当错误。
                turns = []
                total = 0
                available = false
                hasLoaded = true
                errorMessage = nil
                return
            }
            turns = []
            total = 0
            available = true
            hasLoaded = false
            errorMessage = Self.friendlyMessage(error)
        }
    }

    private func makeClient() throws -> AIHubDirectClient {
        if let client { return client }
        guard let baseURL = profile.resolvedBaseURL else { throw AIHubDirectError.invalidBaseURL }
        guard let credentials = AIHubPairedCredentials.load(profileID: profile.id.uuidString) else {
            throw AIHubDirectError.invalidCredentials
        }
        let created = AIHubDirectClient(baseURL: baseURL, credentials: credentials)
        client = created
        return created
    }

    private static func friendlyMessage(_ error: Error) -> String {
        if let responseError = error as? TurnOutlineResponseError {
            return responseError.localizedDescription
        }
        guard let hub = error as? AIHubDirectError else {
            return "读取轮次列表失败：\(error.localizedDescription)"
        }
        switch hub {
        case .invalidBaseURL, .invalidCredentials, .invalidTicket:
            return hub.localizedDescription
        case .invalidRequest(let message):
            return message.isEmpty ? hub.localizedDescription : message
        case .network(let message):
            return "无法读取轮次列表：\(message)"
        case .http(let status, let code, let message, _):
            if status == 404 || code == "session-not-found" || code == "subagent-not-found" {
                return "会话不存在或已在电脑端删除。"
            }
            if status == 403 || code == "subagent-unauthorized" {
                return "没有权限读取该会话的轮次记录，请检查电脑端权限或重新配对。"
            }
            if status == 401 {
                return "设备凭据已失效，请返回远程列表重新配对。"
            }
            if status >= 500 {
                return "电脑端轮次服务暂时不可用（HTTP \(status)），请稍后重试。"
            }
            if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return message
            }
            return hub.localizedDescription
        case .unauthorized(let reason):
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? hub.localizedDescription : trimmed
        case .rateLimited(_):
            return hub.localizedDescription
        case .permissionDenied, .outsideAllowed:
            return "没有权限读取该会话的轮次记录，请检查电脑端权限或重新配对。"
        case .sessionActive:
            return hub.localizedDescription
        case .invalidResponse, .decryptionFailed, .unsupportedCompression:
            return "轮次列表响应无法解析，请重试；若持续出现请检查电脑端插件版本。"
        }
    }
}

// MARK: - 共享 Sheet（HM 风格：玻璃背景 + 搜索 + 列表/状态）

struct TurnNavigationSheet: View {
    enum Source {
        case local([TurnOutlineEntry])
        case remote(RemoteTurnOutlineLoader)
    }

    let source: Source
    /// 行点击只登记一次意图；宿主在 Sheet 真正关闭后解析 UUID。
    let onSelect: (TurnOutlineEntry, Int?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var appliedQuery = ""
    @State private var didSelect = false

    var body: some View {
        NavigationStack {
            ZStack {
                HMBackdrop()
                VStack(spacing: 0) {
                    TurnNavigationSearch(appliedQuery: $appliedQuery)
                    switch source {
                    case .local(let entries):
                        TurnNavigationResults(allEntries: entries,
                                              appliedQuery: appliedQuery,
                                              total: entries.count,
                                              isRemote: false) { entry in
                            select(entry, allEntries: entries)
                        }
                    case .remote(let loader):
                        RemoteTurnNavigationPanel(loader: loader, appliedQuery: appliedQuery, onPick: select)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .tint(HMColor.accent)
            .navigationTitle("轮次导航")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HMSheetCloseButton(accessibilityLabel: "关闭轮次导航") {
                        dismiss()
                    }
                }
            }
        }
    }

    private func select(_ entry: TurnOutlineEntry, allEntries: [TurnOutlineEntry]) {
        guard !didSelect else { return }
        didSelect = true
        HMHaptics.tap()
        onSelect(entry, allEntries.nextSeq(after: entry))
        dismiss()
    }
}

/// 输入过程中只更新搜索栏，不把每个按键传给轮次列表。
private struct TurnNavigationSearch: View {
    @Binding var appliedQuery: String
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
                    .accessibilityHidden(true)
                TextField("搜索提问、回答或输入轮号", text: $query)
                    .font(.system(size: 17))
                    .foregroundStyle(HMColor.textPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { appliedQuery = query }
                    .accessibilityLabel("搜索轮次")
                if !query.isEmpty {
                    Button {
                        HMHaptics.tap()
                        query = ""
                        appliedQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(HMColor.textTertiary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, query.isEmpty ? 12 : 4)
            .frame(minHeight: 44)
            .background(HMColor.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text("轮号按第 1 轮起显示；搜索提问或回答不区分大小写，输入纯数字按显示轮号精确查找。")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .task(id: query) { [query] in
            guard query != appliedQuery else { return }
            if !query.isEmpty {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            guard !Task.isCancelled, appliedQuery != query else { return }
            appliedQuery = query
        }
    }
}

private struct RemoteTurnNavigationPanel: View {
    @ObservedObject var loader: RemoteTurnOutlineLoader
    let appliedQuery: String
    let onPick: (TurnOutlineEntry, [TurnOutlineEntry]) -> Void
    @State private var loadAttempt = 0

    var body: some View {
        ZStack {
            if loader.isLoading {
                loadingState
            } else if let message = loader.errorMessage {
                errorState(message)
            } else if loader.hasLoaded {
                TurnNavigationResults(allEntries: loader.turns,
                                      appliedQuery: appliedQuery,
                                      total: loader.total,
                                      isRemote: true) { entry in onPick(entry, loader.turns) }
            } else {
                loadingState
            }
        }
        .task(id: loadAttempt) {
            await loader.load()
        }
        .onDisappear {
            loader.cancel()
        }
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .tint(HMColor.accent)
            Text("正在加载轮次记录…")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("正在加载轮次记录")
    }

    private func errorState(_ message: String) -> some View {
        return ScrollView {
            VStack(spacing: 12) {
                HMStateCard(icon: "exclamationmark.triangle",
                            title: "加载轮次失败",
                            message: message,
                            tint: HMColor.danger)
                Button {
                    HMHaptics.tap()
                    loadAttempt &+= 1
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                        Text("重试")
                            .font(.system(size: 14, weight: .regular))
                    }
                    .foregroundStyle(HMColor.accent)
                    .padding(.horizontal, 18)
                    .frame(height: 44)
                    .background(HMColor.accentSoft, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(HMScaleButtonStyle())
                .accessibilityLabel("重新加载轮次记录")
            }
            .padding(16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct TurnNavigationResults: View {
    let allEntries: [TurnOutlineEntry]
    let appliedQuery: String
    let total: Int
    let isRemote: Bool
    let onPick: (TurnOutlineEntry) -> Void

    @State private var filtered: (request: TurnOutlineQuery.Request, indices: [Int])?

    var body: some View {
        let normalizedQuery = appliedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = TurnOutlineQuery.Request(entries: allEntries, query: normalizedQuery)
        let needsFilter = !normalizedQuery.isEmpty && !allEntries.isEmpty
        let matches = needsFilter && filtered?.request == request ? filtered?.indices : nil
        let rows = TurnOutlineQuery.Rows(entries: allEntries, matches: matches)
        Group {
            if needsFilter && matches == nil {
                ProgressView().tint(HMColor.accent).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                results(rows, normalizedQuery: normalizedQuery)
            }
        }
        .task(id: request) {
            guard needsFilter else { filtered = nil; return }
            guard matches == nil else { return }
            guard let indices = try? await request.matchingIndices(), !Task.isCancelled else { return }
            filtered = (request, indices)
        }
    }

    @ViewBuilder
    private func results(_ rows: TurnOutlineQuery.Rows, normalizedQuery: String) -> some View {
        let displayCount = normalizedQuery.isEmpty && isRemote ? max(total, rows.count) : rows.count
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("共 \(displayCount) 轮")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                    .accessibilityLabel("共 \(displayCount) 轮")
                Spacer(minLength: 4)
                if !normalizedQuery.isEmpty {
                    Text("筛选结果")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(HMColor.textSecondary)
                }
            }
            .padding(.horizontal, HMMetrics.pagePadding)
            .padding(.bottom, 8)

            if allEntries.isEmpty {
                ScrollView {
                    HMStateCard(icon: "list.bullet",
                                title: "暂无轮次记录",
                                message: isRemote ? "此会话暂无轮次记录" : "当前会话还没有轮次记录",
                                tint: HMColor.textSecondary)
                        .padding(16)
                }
            } else if rows.isEmpty {
                ScrollView {
                    HMStateCard(icon: "magnifyingglass",
                                title: "没有匹配的轮次",
                                message: "试试更短的关键词，或输入显示轮号（例如第 1 轮输入 1）。",
                                tint: HMColor.textSecondary)
                        .padding(16)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(rows) { row in
                            TurnNavigationRow(entry: row.entry, displayNumber: row.displayNumber) {
                                onPick(row.entry)
                            }
                        }
                    }
                    .padding(.horizontal, HMMetrics.pagePadding)
                    .padding(.top, 2)
                    .padding(.bottom, 24)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .id(normalizedQuery)
            }
        }
    }
}

private struct TurnNavigationRow: View {
    let entry: TurnOutlineEntry
    let displayNumber: Int
    let onTap: () -> Void

    private var promptText: String {
        let text = TurnOutlineQuery.previewText(entry.prompt)
        return text.isEmpty ? "（无提问摘要）" : text
    }

    private var responseText: String {
        let text = TurnOutlineQuery.previewText(entry.response)
        return text.isEmpty ? "（暂无回答摘要）" : text
    }

    var body: some View {
        let prompt = promptText
        let response = responseText
        Button {
            onTap()
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text("第 \(displayNumber) 轮")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HMColor.accent)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(HMColor.textTertiary)
                }
                summaryLine(tag: "问", text: prompt, lineLimit: 2, tint: HMColor.accent)
                summaryLine(tag: "答", text: response, lineLimit: 3, tint: HMColor.textSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HMColor.surface, in: RoundedRectangle(cornerRadius: HMMetrics.radiusM, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: HMMetrics.radiusM, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(displayNumber) 轮。提问：\(prompt)。回答：\(response)")
        .accessibilityHint("收起轮次导航并跳转到这一轮")
        .accessibilityAddTraits(.isButton)
    }

    private func summaryLine(tag: String, text: String, lineLimit: Int, tint: Color) -> some View {
        return HStack(alignment: .top, spacing: 7) {
            Text(tag)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 18, height: 18)
                .background(tint.opacity(0.12), in: Circle())
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 14, weight: tag == "问" ? .medium : .regular))
                .foregroundStyle(tag == "问" ? HMColor.textPrimary : HMColor.textSecondary)
                .lineLimit(lineLimit)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
