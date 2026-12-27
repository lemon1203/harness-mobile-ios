import Combine
import Foundation
import SwiftUI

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
    static func matches(_ entry: TurnOutlineEntry, displayNumber: Int, query raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if trimmed.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(trimmed) {
            return displayNumber == number
        }
        let lowered = trimmed.lowercased()
        return entry.prompt.lowercased().contains(lowered)
            || entry.response.lowercased().contains(lowered)
    }

    /// 按完整大纲 `allEntries`（已按 wire turn/seq 升序）计算显示轮号；
    /// 筛选只产生子集，卡片保留其在完整大纲中的显示轮号，不按筛选结果重新编号。
    static func filter(_ entries: [TurnOutlineEntry],
                       in allEntries: [TurnOutlineEntry],
                       query: String) -> [TurnOutlineEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return entries }
        let displayNumbers = Self.displayNumbers(in: allEntries)
        return entries.filter { matches($0,
                                        displayNumber: displayNumbers[$0.turn] ?? 0,
                                        query: trimmed) }
    }

    /// wire turn → 完整大纲中的 1-based 显示轮号。
    static func displayNumbers(in allEntries: [TurnOutlineEntry]) -> [Int: Int] {
        Dictionary(allEntries.enumerated().map { ($0.element.turn, $0.offset + 1) },
                   uniquingKeysWith: { first, _ in first })
    }

    static func previewText(_ raw: String) -> String {
        raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

extension Array where Element == TurnOutlineEntry {
    /// 当前轮次之后最近一条大纲（按 seq）作为本轮事件区间上界；没有则到事件窗口末尾。
    func nextSeq(after entry: TurnOutlineEntry) -> Int? {
        compactMap { $0.seq > entry.seq ? $0.seq : nil }.min()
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

    func cancel() {
        generation = UUID()
        isLoading = false
    }

    func load() async {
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

            while true {
                try Task.checkCancellation()
                guard generation == token, sessionID == sid else { return }
                let reply = try await client.sessionTurnOutline(sessionId: sid,
                                                                limit: Self.pageLimit,
                                                                cursor: cursor)
                try Task.checkCancellation()
                guard generation == token, sessionID == sid else { return }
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
    /// 行点击：先 dismiss()，再回调 (entry, 该轮下一条大纲 seq 作为事件区间上界)。
    let onSelect: (TurnOutlineEntry, Int?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var appliedQuery = ""

    var body: some View {
        NavigationStack {
            ZStack {
                HMBackdrop()
                VStack(spacing: 0) {
                    searchArea
                    switch source {
                    case .local(let entries):
                        TurnNavigationResults(allEntries: entries,
                                              appliedQuery: appliedQuery,
                                              total: entries.count,
                                              isRemote: false) { entry in
                            select(entry, allEntries: entries)
                        }
                    case .remote(let loader):
                        RemoteTurnNavigationPanel(loader: loader, appliedQuery: appliedQuery) { entry in
                            select(entry, allEntries: loader.turns)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .tint(HMColor.accent)
            .navigationTitle("轮次导航")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        HMHaptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("关闭轮次导航")
                }
            }
        }
        .task(id: query) {
            if query == appliedQuery { return }
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            appliedQuery = query
        }
    }

    private var searchArea: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
                    .accessibilityHidden(true)
                TextField("搜索提问、回答或输入轮号", text: $query)
                    .font(.system(size: 14))
                    .foregroundStyle(HMColor.textPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .accessibilityLabel("搜索轮次")
                if !query.isEmpty {
                    Button {
                        HMHaptics.tap()
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(HMColor.textTertiary)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, query.isEmpty ? 12 : 4)
            .frame(minHeight: 42)
            .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(HMColor.hairline, lineWidth: 0.8)
            )
            Text("轮号按第 1 轮起显示；搜索提问或回答不区分大小写，输入纯数字按显示轮号精确查找。")
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(HMColor.textTertiary)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, HMMetrics.pagePadding)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private func select(_ entry: TurnOutlineEntry, allEntries: [TurnOutlineEntry]) {
        HMHaptics.tap()
        let nextSeq = allEntries.nextSeq(after: entry)
        dismiss()
        onSelect(entry, nextSeq)
    }
}

private struct RemoteTurnNavigationPanel: View {
    @ObservedObject var loader: RemoteTurnOutlineLoader
    let appliedQuery: String
    let onPick: (TurnOutlineEntry) -> Void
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
                                      isRemote: true,
                                      onPick: onPick)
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
                .font(.system(size: 13.5, weight: .medium))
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
                            .font(.system(size: 13.5, weight: .semibold))
                    }
                    .foregroundStyle(HMColor.accent)
                    .padding(.horizontal, 18)
                    .frame(height: 40)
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

    private var normalizedQuery: String {
        appliedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filtered: [TurnOutlineEntry] {
        TurnOutlineQuery.filter(allEntries, in: allEntries, query: appliedQuery)
    }

    private var displayCount: Int {
        if normalizedQuery.isEmpty {
            return isRemote ? max(total, allEntries.count) : allEntries.count
        }
        return filtered.count
    }

    private var displayNumbers: [Int: Int] {
        TurnOutlineQuery.displayNumbers(in: allEntries)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("共 \(displayCount) 轮")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                    .accessibilityLabel("共 \(displayCount) 轮")
                Spacer(minLength: 4)
                if !normalizedQuery.isEmpty {
                    Text("筛选结果")
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(HMColor.textTertiary)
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
            } else if filtered.isEmpty {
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
                        ForEach(filtered) { entry in
                            TurnNavigationRow(entry: entry,
                                              displayNumber: displayNumbers[entry.turn] ?? 0) {
                                onPick(entry)
                            }
                        }
                    }
                    .padding(.horizontal, HMMetrics.pagePadding)
                    .padding(.top, 2)
                    .padding(.bottom, 24)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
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
        Button {
            onTap()
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text("第 \(displayNumber) 轮")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(HMColor.accent)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(HMColor.textTertiary)
                }
                summaryLine(tag: "问", text: promptText, lineLimit: 2, tint: HMColor.accent)
                summaryLine(tag: "答", text: responseText, lineLimit: 3, tint: HMColor.textSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(HMColor.hairline, lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(HMScaleButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(displayNumber) 轮。提问：\(promptText)。回答：\(responseText)")
        .accessibilityHint("收起轮次导航并跳转到这一轮")
        .accessibilityAddTraits(.isButton)
    }

    private func summaryLine(tag: String, text: String, lineLimit: Int, tint: Color) -> some View {
        return HStack(alignment: .top, spacing: 7) {
            Text(tag)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 18, height: 18)
                .background(tint.opacity(0.12), in: Circle())
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 13, weight: tag == "问" ? .medium : .regular))
                .foregroundStyle(tag == "问" ? HMColor.textPrimary : HMColor.textSecondary)
                .lineLimit(lineLimit)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
