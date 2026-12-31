import Foundation
import SwiftUI

// 官方 DSH Chat 过程展示的纯数据/文案规则（dsh-client-ui-chat、dsh-client-ui-tool、dsh-client-ui-conversation）。
// 不读写网络、不保存 UI 状态；本机/远程 builder 都输出这里的 DTO，视图只消费该 DTO。

enum OfficialWorkStepsMode: String, CaseIterable, Identifiable, Hashable {
    case compact
    case standard
    case detailed
    case verbose

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: return "简洁"
        case .standard: return "标准"
        case .detailed: return "详细"
        case .verbose: return "完全展开"
        }
    }

    /// 官方 presentation-policy.ts POLICIES 矩阵（collapseTiming/foldedReplies 独立于档位）。
    func policy(collapseTiming: OfficialCollapseTiming = .completion,
                foldedReplies: OfficialFoldedReplies = .all) -> OfficialPresentationPolicy {
        let spec: (fold: Bool, grouping: OfficialStepGrouping, live: Bool, reasoning: Bool, calls: Bool)
        switch self {
        case .compact: spec = (true, .collapsed, false, false, false)
        case .standard: spec = (true, .collapsed, true, true, false)
        case .detailed: spec = (true, .history, true, true, false)
        case .verbose: spec = (false, .none, false, true, true)
        }
        return OfficialPresentationPolicy(mode: self,
                                          collapseTiming: collapseTiming,
                                          foldedReplies: foldedReplies,
                                          foldCompletedTurns: spec.fold,
                                          stepGrouping: spec.grouping,
                                          liveProcessDetail: spec.live,
                                          settledReasoningPreview: spec.reasoning,
                                          programCallsOpen: spec.calls)
    }
}

/// 官方 chat-settings.ts COLLAPSE_TIMINGS（默认 completion）。
enum OfficialCollapseTiming: String, CaseIterable, Identifiable, Hashable {
    case completion
    case nextInput = "next-input"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .completion: return "回答结束后"
        case .nextInput: return "下次有新消息时"
        }
    }
}

/// 官方 presentation-policy.ts stepGrouping。
enum OfficialStepGrouping: String, Equatable {
    case collapsed
    case history
    case none
}

/// 官方 ChatPresentationPolicy：四档 × 收起时机 × 收起后回复。
struct OfficialPresentationPolicy: Equatable {
    let mode: OfficialWorkStepsMode
    let collapseTiming: OfficialCollapseTiming
    let foldedReplies: OfficialFoldedReplies
    let foldCompletedTurns: Bool
    let stepGrouping: OfficialStepGrouping
    let liveProcessDetail: Bool
    let settledReasoningPreview: Bool
    /// 官方只作用于 ui-tool code 行变体的程序调用（subCalls）：移动插件过程数据没有 subCalls，
    /// 本端不展示也不伪造程序调用子调用 → 恒 N/A（字段保留以完整镜像官方策略矩阵）。
    let programCallsOpen: Bool

    /// 官方 step-process.ts stepRunsGrouped：collapsed 恒分组；history 仅关闭且不延迟收起的轮次分组；none 不分组。
    static func stepRunsGrouped(_ grouping: OfficialStepGrouping, turnOpen: Bool, deferCollapse: Bool) -> Bool {
        grouping == .collapsed || (grouping == .history && !turnOpen && !deferCollapse)
    }
}

enum OfficialReasoningPreview {
    static func firstLine(_ text: String) -> String {
        let normalized = normalizeNewlines(text)
        guard let newline = normalized.firstIndex(of: "\n") else { return normalized }
        return String(normalized[..<newline])
    }

    /// 官方最新完成段落首行：/\r?\n(?:[\t ]*\r?\n)+/ 分段，段内首行 trim 非空；末段需有换行。
    static func latestCompletedParagraphFirstLine(_ text: String) -> String {
        let normalized = normalizeNewlines(text)
        var summary = ""
        var paragraphStart = normalized.startIndex
        var searchStart = normalized.startIndex
        while true {
            let next = separator(in: normalized, from: searchStart)
            let paragraphEnd = next?.firstNewline ?? normalized.endIndex
            if let newline = normalized[paragraphStart...].firstIndex(of: "\n"), newline <= paragraphEnd {
                let candidate = String(normalized[paragraphStart..<newline])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty { summary = candidate }
            }
            guard let next else { return summary }
            paragraphStart = next.end
            searchStart = next.end
        }
    }

    /// Swift Character 把 "\r\n" 视为单个 Character；按官方 JS `\r?\n` 口径只把 CRLF 规范成 LF（孤立 '\r' 不处理）。
    private static func normalizeNewlines(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
    }

    static func summary(text: String, running: Bool) -> String {
        let summaryText = running ? latestCompletedParagraphFirstLine(text) : firstLine(text)
        return summaryText.replacingOccurrences(of: "**", with: "")
    }

    static func preview(summary: String, expanded: Bool, running: Bool,
                        policy: OfficialPresentationPolicy) -> String? {
        guard !expanded, !summary.isEmpty, running || policy.settledReasoningPreview else { return nil }
        return summary
    }

    private struct SeparatorMatch { let end: String.Index; let firstNewline: String.Index }

    private static func lineBreak(in text: String,
                                  at index: String.Index) -> (end: String.Index, newline: String.Index)? {
        guard index < text.endIndex else { return nil }
        if text[index] == "\n" { return (text.index(after: index), index) }
        guard text[index] == "\r" else { return nil }
        let next = text.index(after: index)
        guard next < text.endIndex, text[next] == "\n" else { return nil }
        return (text.index(after: next), next)
    }

    private static func separator(in text: String, from start: String.Index) -> SeparatorMatch? {
        var cursor = start
        while cursor < text.endIndex {
            if let first = lineBreak(in: text, at: cursor) {
                var end = first.end
                var repetitions = 0
                while true {
                    var probe = end
                    while probe < text.endIndex, text[probe] == "\t" || text[probe] == " " {
                        probe = text.index(after: probe)
                    }
                    guard let next = lineBreak(in: text, at: probe) else { break }
                    end = next.end
                    repetitions += 1
                }
                if repetitions > 0 { return SeparatorMatch(end: end, firstNewline: first.newline) }
            }
            cursor = text.index(after: cursor)
        }
        return nil
    }
}

enum OfficialFoldedReplies: String, CaseIterable, Identifiable, Hashable {
    case all
    case final

    var id: String { rawValue }
    var title: String { self == .all ? "全部回复" : "仅最终回答" }
}

enum OfficialProcessCategory: String, CaseIterable, Hashable {
    case thinking
    case read
    case readImage
    case search
    case write
    case edit
    case commands
    case code
    case webSearch
    case webFetch
    case subagents
    case plan
    case questions
    case tools
    case context

    /// 精确匹配官方 process-activity.ts；不转小写、不剥命名空间、不按 provider/参数猜。
    static func forToolName(_ name: String) -> OfficialProcessCategory {
        if name == "read" { return .read }
        if name == "read_image" { return .readImage }
        if name == "grep" || name == "glob" || name.hasSuffix("_inspect") { return .search }
        if name == "write" { return .write }
        if name == "edit" || name == "apply_patch" { return .edit }
        if ["bash", "pwsh", "exec_command", "write_stdin"].contains(name) || name.hasPrefix("terminal_") { return .commands }
        if name == "run_code" || name == "cua_run_code" { return .code }
        if name == "web_search" { return .webSearch }
        if name == "web_fetch" { return .webFetch }
        if name == "subagent" || name.hasPrefix("subagent_") { return .subagents }
        if ["todo_write", "create_goal", "update_goal", "get_goal"].contains(name) { return .plan }
        if ["ask_user_question", "request_user_input"].contains(name) { return .questions }
        return .tools
    }

    var iconAsset: String {
        switch self {
        case .thinking: return "OfficialIcon-think-outline"
        case .read, .readImage, .webFetch: return "OfficialIcon-browse-outline"
        case .search: return "OfficialIcon-search-outline"
        case .write, .edit: return "OfficialIcon-edit-outline"
        case .commands: return "OfficialIcon-api-outline"
        case .code: return "OfficialIcon-code-outline"
        case .webSearch: return "OfficialIcon-globe-outline"
        case .subagents: return "OfficialIcon-agents-outline"
        case .plan: return "OfficialIcon-plan-outline"
        case .questions: return "OfficialIcon-question-outline"
        case .tools: return "OfficialIcon-sparkle"
        case .context: return "OfficialIcon-context-injection-outline"
        }
    }

    var runningTitle: String {
        switch self {
        case .thinking: return "正在分析请求"
        case .read: return "正在读取文件"
        case .readImage: return "正在读取图片"
        case .search: return "正在搜索代码"
        case .write: return "正在写入文件"
        case .edit: return "正在编辑文件"
        case .commands: return "正在运行命令"
        case .code: return "正在运行代码"
        case .webSearch: return "正在搜索网页"
        case .webFetch: return "正在访问网页"
        case .subagents: return "正在协调子智能体"
        case .plan: return "正在更新计划"
        case .questions: return "等待你的操作"
        case .tools: return "正在调用工具"
        case .context: return "正在分析请求"
        }
    }

    var preparingTitle: String {
        switch self {
        case .thinking, .tools: return "准备调用工具"
        case .read: return "准备读取文件"
        case .readImage: return "准备读取图片"
        case .search: return "准备搜索代码"
        case .write: return "准备写入文件"
        case .edit: return "准备编辑文件"
        case .commands: return "准备运行命令"
        case .code: return "准备运行代码"
        case .webSearch: return "准备搜索网页"
        case .webFetch: return "准备访问网页"
        case .subagents: return "准备协调子智能体"
        case .plan: return "准备更新计划"
        case .questions: return "准备提问"
        case .context: return "正在分析请求"
        }
    }

    var completedTitle: String {
        switch self {
        case .thinking: return "已完成分析"
        case .read: return "已读取文件"
        case .readImage: return "已读取图片"
        case .search: return "已搜索代码"
        case .write: return "已写入文件"
        case .edit: return "修改了文件"
        case .commands: return "执行了命令"
        case .code: return "运行了代码"
        case .webSearch: return "已搜索网页"
        case .webFetch: return "已访问网页"
        case .subagents: return "已协调子智能体"
        case .plan: return "更新了计划"
        case .questions: return "向用户提出了问题"
        case .tools: return "已调用工具"
        case .context: return "已注入上下文"
        }
    }
}

enum OfficialCopy {
    static let running = "运行中"
    static let failed = "失败"
    static let stopped = "已停止"
    static let preparing = "正在准备调用"
    static let taskStopped = "任务已停止"
    static let turnError = "本轮运行失败"
    static let maxTokens = "已达到输出 token 上限"
    static let maxTokensHint = "回答被截断，已有输出保留在对话中。发送“继续”可让模型接着输出。"
    static let think = "思考"
    static let retryActive = "正在重试模型请求"
    static let retryStarted = "已重试模型请求"
    static let retryScheduled = "等待重试模型请求"
    static let retryCancelled = "模型请求重试已取消"
    static let deepDiving = "深度求索中"
    static let worked = "已完成"
    static let stoppedLabel = "已停止"
    static let failedLabel = "处理失败"
    static let durationSeconds = "秒"
    static let durationMinutes = "分"
    static let durationHours = "小时"
}

enum OfficialDuration {
    /// 官方 formatRunDuration：向下取整秒，分/时仅到量显示，不补前导零，数字与单位紧邻。
    static func parts(milliseconds: Double) -> String {
        let total = max(0, Int(floor(milliseconds / 1000)))
        let hours = total / 3600
        let minutes = (total / 60) % 60
        let seconds = total % 60
        var output = ""
        if hours > 0 { output += "\(hours)\(OfficialCopy.durationHours)" }
        if total >= 60 { output += "\(minutes)\(OfficialCopy.durationMinutes)" }
        output += "\(seconds)\(OfficialCopy.durationSeconds)"
        return output
    }

    static func turnElapsed(startedAt: Date?, endedAt: Date?) -> String? {
        guard let startedAt, let endedAt else { return nil }
        let ms = max(1000, endedAt.timeIntervalSince(startedAt) * 1000)
        return parts(milliseconds: ms)
    }
}

enum OfficialTurnDisplay {
    static func isFailureKind(_ raw: String?) -> Bool {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return false }
        return ["aborted", "interrupted", "error"].contains(value)
    }

    /// 官方 TurnProcessNodeView 文本。running/open 不显示该控件。
    static func headerTitle(turn rawKind: String?, startedAt: Date?, endedAt: Date?) -> String? {
        guard let rawKind else { return nil }
        let kind = rawKind.lowercased()
        if kind == "aborted" || kind == "interrupted" { return OfficialCopy.stoppedLabel }
        if kind == "error" { return OfficialCopy.failedLabel }
        // completed / max-tokens / forked / 未知完成态：官方走 completed 分支，不使用内部对账 kind 决定显示。
        guard let elapsed = OfficialDuration.turnElapsed(startedAt: startedAt, endedAt: endedAt) else {
            return OfficialCopy.worked
        }
        return "已完成，用时 \(elapsed)"
    }

    static func runningIndicator(startedAt: Date?, now: Date) -> String {
        guard let startedAt else { return OfficialCopy.deepDiving }
        let ms = max(0, now.timeIntervalSince(startedAt) * 1000)
        return "深度求索中，用时 \(OfficialDuration.parts(milliseconds: ms)) ···"
    }
}

// MARK: - 活动摘要

struct OfficialProcessSummary: Equatable {
    let counts: [(category: OfficialProcessCategory, count: Int)]
    let running: OfficialProcessCategory?
    let runningDetail: String?
    let preparing: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.running == rhs.running
            && lhs.runningDetail == rhs.runningDetail
            && lhs.preparing == rhs.preparing
            && lhs.counts.map({ "\($0.category.rawValue):\($0.count)" })
                == rhs.counts.map({ "\($0.category.rawValue):\($0.count)" })
    }
}

enum OfficialProcessText {
    static func combined(_ counts: [(category: OfficialProcessCategory, count: Int)]) -> String {
        let labels = counts.prefix(3).map { $0.category.completedTitle }
        guard let first = labels.first else { return OfficialProcessCategory.thinking.completedTitle }
        let continuation: (String) -> String = { label in
            guard let head = label.first else { return label }
            return String(head).lowercased() + String(label.dropFirst())
        }
        if labels.count == 1 { return first }
        if labels.count == 2 {
            let second = (first.hasPrefix("已") && labels[1].hasPrefix("已"))
                ? String(labels[1].dropFirst())
                : labels[1]
            return "\(first)并\(continuation(second))"
        }
        let joined = [first, continuation(labels[1]), continuation(labels[2])].joined(separator: "，")
        return counts.count > 3 ? "\(joined)等" : joined
    }

    static func completedTitle(_ summary: OfficialProcessSummary) -> String {
        combined(summary.counts)
    }

    static func thinkingTitle(_ summary: OfficialProcessSummary) -> String {
        guard let first = summary.counts.first, first.category != .context else {
            return OfficialProcessCategory.thinking.runningTitle
        }
        return "\(combined(summary.counts))，正在思考下一步"
    }

    /// 返回运行组标签和（标准模式可追加的）实时详情；preparing 由 summary 携带。
    static func runningTitle(_ summary: OfficialProcessSummary) -> String {
        if summary.preparing {
            return (summary.running ?? .thinking).preparingTitle
        }
        if let running = summary.running {
            return running.runningTitle
        }
        return thinkingTitle(summary)
    }
}

enum OfficialToolDetail {
    static let fieldPriority = [
        "title", "description", "objective", "task", "task_name", "name", "question", "questions",
        "prompt", "message", "command", "cmd", "queries", "query", "pattern", "url", "uri",
        "file_path", "path", "target", "action", "status",
    ]

    static func normalize(_ raw: String) -> String {
        let collapsed = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return graphemePrefix(collapsed, limit: 160)
    }

    private static func graphemePrefix(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let prefix = String(text.prefix(max(0, limit - 1))).trimmingCharacters(in: .whitespaces)
        return prefix + "…"
    }

    static func summary(toolName: String?, rawArgs: String?) -> String? {
        if let rawArgs, let data = rawArgs.data(using: .utf8),
           let object = (try? JSONSerialization.jsonObject(with: data)) as? JSONObject {
            for key in fieldPriority {
                guard let value = object[key] else { continue }
                var candidate: String?
                if let text = value as? String {
                    candidate = text
                } else if let array = value as? [Any], array.allSatisfy({ $0 is String }) {
                    candidate = array.compactMap { $0 as? String }.joined(separator: ", ")
                } else if key == "questions", let array = value as? [JSONObject] {
                    candidate = array.compactMap { $0["question"] as? String }.first
                }
                guard let candidate else { continue }
                let normalized = normalize(candidate)
                if !normalized.isEmpty { return normalized }
            }
        }
        return toolName.flatMap { $0.isEmpty ? nil : $0 }
    }
}

enum OfficialToolPresentation {
    enum Phase: String {
        case preparing
        case running
        case ok
        case error
        case stopped
        case unknown
    }

    static func phase(_ raw: String?) -> Phase {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "preparing", "pending", "queued": return .preparing
        case "running", "started", "in_progress", "inprogress", "live": return .running
        case "ok", "done", "success", "completed", "succeeded": return .ok
        case "error", "failed", "failure": return .error
        case "stopped", "aborted", "interrupted", "cancelled", "canceled", "max-tokens": return .stopped
        default: return .unknown
        }
    }

    static func statusLabel(_ phase: Phase) -> String? {
        switch phase {
        case .preparing: return OfficialCopy.preparing
        case .running: return OfficialCopy.running
        case .error: return OfficialCopy.failed
        case .stopped: return OfficialCopy.stopped
        case .ok, .unknown: return nil
        }
    }

    static func title(toolName: String?) -> String {
        guard let name = toolName, !name.isEmpty else { return "工具调用" }
        let titles: [String: String] = [
            "search": "搜索", "read": "读取", "bash": "运行命令", "write": "写入", "edit": "编辑",
            "apply_patch": "编辑", "code": "源代码", "generic": "工具调用", "inspect": "查询 Cordis 环境",
            "runCordis": "运行 Cordis 插件", "stopCordis": "停止 Cordis 插件", "removeCordis": "移除 Cordis 插件",
            "pwsh": "运行命令", "readImage": "读取图片", "officeRender": "渲染文档", "officeConvert": "转换文档",
            "officeRecalculate": "重算工作簿", "grep": "搜索文件内容", "glob": "查找文件",
            "webSearch": "网页搜索", "webFetch": "网页获取", "createGoal": "创建目标", "getGoal": "查看目标",
            "updateGoal": "更新目标", "createSchedule": "创建自动化任务", "listSchedules": "查看自动化任务",
            "viewSchedule": "查看自动化任务详情", "editSchedule": "编辑自动化任务", "deleteSchedule": "删除自动化任务",
            "updateSchedule": "修改自动化任务", "inspectProviders": "检查提供方", "queryRuntime": "查询运行时",
            "inspectPlugins": "检查动态插件", "workflow": "运行工作流", "ralph": "运行循环工作流",
            "readEvent": "读取事件", "searchEvents": "搜索事件", "traceEvent": "追踪事件", "searchSessions": "搜索会话",
            "traceSession": "追踪会话", "listModels": "查看可用模型", "subagent": "创建子智能体",
            "subagentFork": "派生子智能体", "listAgents": "查看子智能体", "sendMessage": "发送消息",
            "interruptAgent": "中断智能体", "listJobs": "查看后台任务", "readJob": "读取任务输出",
            "killJob": "取消后台任务", "openTerminal": "创建终端", "readTerminal": "读取终端",
            "listTerminals": "查看终端", "signalTerminal": "发送终端信号", "closeTerminal": "关闭终端",
            "lsp": "查询代码符号", "spawnTeammate": "创建队友", "createTeamTask": "创建团队任务",
            "getTeamTask": "读取团队任务", "updateTeamTask": "更新团队任务", "listTeamTasks": "查看团队任务",
            "waitAgent": "等待消息…", "todo.rowTitle": "更新任务清单", "ask.rowTitle": "提问",
        ]
        let keys: [String: String] = [
            "apply_patch": "apply_patch", "cordis_package_inspect": "inspect",
            "cordis_runtime_inspect": "inspect", "cordis_run": "runCordis", "cordis_stop": "stopCordis",
            "cordis_undefine": "removeCordis", "pwsh": "pwsh", "read_image": "readImage",
            "todo_write": "todo.rowTitle", "ask_user_question": "ask.rowTitle", "create_goal": "createGoal",
            "get_goal": "getGoal", "update_goal": "updateGoal", "schedule_create": "createSchedule",
            "schedule_list": "listSchedules", "schedule_view": "viewSchedule", "schedule_edit": "editSchedule",
            "schedule_delete": "deleteSchedule", "schedule_update": "updateSchedule", "cordis_inspect": "inspect",
            "cordis_inspect_list": "inspectProviders", "cordis_inspect_query": "queryRuntime",
            "cordis_inspect_self": "inspectPlugins", "workflow": "workflow", "ralph": "ralph",
            "session_event_read": "readEvent", "session_event_search": "searchEvents", "session_event_trace": "traceEvent",
            "session_search": "searchSessions", "session_trace": "traceSession", "list_subagent_models": "listModels",
            "subagent": "subagent", "subagent_fork": "subagentFork", "list_agents": "listAgents",
            "send_message": "sendMessage", "session_send_message": "sendMessage", "interrupt_agent": "interruptAgent",
            "job_list": "listJobs", "job_output": "readJob", "job_kill": "killJob", "terminal_open": "openTerminal",
            "terminal_read": "readTerminal", "terminal_list": "listTerminals", "terminal_signal": "signalTerminal",
            "terminal_close": "closeTerminal", "lsp": "lsp", "spawn_teammate": "spawnTeammate",
            "team_task_create": "createTeamTask", "team_task_get": "getTeamTask", "team_task_update": "updateTeamTask",
            "team_task_list": "listTeamTasks", "wait_agent": "waitAgent",
            "grep": "grep", "glob": "glob", "web_search": "webSearch", "web_fetch": "webFetch",
        ]
        if let key = keys[name], let value = titles[key] { return value }
        switch name {
        case "read": return titles["read"]!
        case "write": return titles["write"]!
        case "edit": return titles["edit"]!
        case "bash": return titles["bash"]!
        case "run_code", "cua_run_code": return "源代码"
        case "read_file": return "读取"
        case "write_file": return "写入"
        default: return "工具调用"
        }
    }
}

// MARK: - 重试

struct OfficialRetryChain: Equatable, Identifiable {
    enum Phase: String { case scheduled, started, cancelled }
    var retryId: String
    var turn: Int?
    var step: Int?
    var retry: Int
    var maxRetries: Int?
    var mode: String?
    var delayMs: Double?
    var phase: Phase = .scheduled
    var failureCode: String?
    var failureMessage: String?
    var scheduledAt: Date?
    var updatedAt: Date?
    /// 仅本机 raw/live 可精确算出的 finallyFailed；nil 表示不知道（历史降级绝不猜）。
    var confirmedFailed: Bool? = nil
    /// 仅实时 reducer 可精确维护：started 请求所属 step 是否仍未闭合；历史恒 false（不猜）。
    var inFlight: Bool = false
    var id: String { retryId }
}

struct OfficialRetryViewState: Equatable {
    let label: String
    let title: String
    let collapsedSuffix: String?
    let delayDetail: String?
    let failureDetail: String?
    let iconAsset: String
    let isRetrying: Bool
    let isFailed: Bool
    let degradationNote: String?
}

struct OfficialTurnHeaderState: Equatable {
    let title: String
    let canCollapse: Bool
    let defaultOpen: Bool
    let isFailed: Bool
    let isStopped: Bool
}

enum OfficialTurnHeaderPresentation {
    static func state(for flow: OfficialTurnFlow) -> OfficialTurnHeaderState? {
        let timeline = flow.timeline
        guard !timeline.isOpen, let kind = timeline.terminalKind else { return nil }
        guard let title = OfficialTurnDisplay.headerTitle(turn: kind,
                                                          startedAt: timeline.startedAt,
                                                          endedAt: timeline.endedAt) else { return nil }
        let alwaysOpen = flow.alwaysOpen
        let canCollapse = flow.hasProcessContent && !alwaysOpen
        return OfficialTurnHeaderState(title: title,
                                       canCollapse: canCollapse,
                                       defaultOpen: alwaysOpen,
                                       isFailed: kind.lowercased() == "error",
                                       isStopped: ["aborted", "interrupted"].contains(kind.lowercased()))
    }

    /// 官方 TurnProcessNodeView `open = !foldable || turnProcess.open`：
    /// verbose（foldCompletedTurns=false）不可折叠且默认展开；detailed+next-input 延迟期默认展开。
    static func displayState(_ state: OfficialTurnHeaderState,
                             policy: OfficialPresentationPolicy,
                             stepDefer: Bool) -> OfficialTurnHeaderState {
        if !policy.foldCompletedTurns {
            return OfficialTurnHeaderState(title: state.title, canCollapse: false, defaultOpen: true,
                                           isFailed: state.isFailed, isStopped: state.isStopped)
        }
        guard stepDefer else { return state }
        return OfficialTurnHeaderState(title: state.title, canCollapse: state.canCollapse, defaultOpen: true,
                                       isFailed: state.isFailed, isStopped: state.isStopped)
    }
}

enum OfficialRetryPresentation {
    static func localizedFailure(code: String?, message: String?) -> String? {
        switch code {
        case "AUTH": return "API 密钥无效"
        case "ACCOUNT_SIGNED_OUT": return "任务已因退出 DeepSeek 登录而停止。"
        case "INTERRUPTED": return "DSH 进程在本轮完成前退出（例如被强制结束、崩溃或关闭超时），重新启动后本轮已中止。未完成的工具调用结果未知。"
        case "ACCOUNT_SIGN_IN_REQUIRED": return "请先登录 DeepSeek，并确认请求地址支持账号认证。"
        case "QUOTA", "ACCOUNT_QUOTA": return "当前请求的额度已用尽"
        default:
            let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    static func viewState(_ chain: OfficialRetryChain, now: Date, isInFlight: Bool = false) -> OfficialRetryViewState {
        let scheduledSeconds = max(1, Int(ceil((chain.delayMs ?? 0) / 1000)))
        let deadline = chain.scheduledAt.map { $0.addingTimeInterval((chain.delayMs ?? 0) / 1000) }
        let waitingActive = chain.phase == .scheduled && deadline.map { $0 > now } == true
        let retrying = waitingActive || (chain.phase == .started && isInFlight)
        let label: String
        if retrying {
            label = OfficialCopy.retryActive
        } else {
            switch chain.phase {
            case .cancelled: label = OfficialCopy.retryCancelled
            case .started: label = OfficialCopy.retryStarted
            case .scheduled: label = OfficialCopy.retryScheduled
            }
        }
        let seconds: Int? = chain.delayMs == nil ? nil : (waitingActive
            ? max(1, Int(ceil(deadline?.timeIntervalSince(now) ?? 0)))
            : scheduledSeconds)
        let maximum: String?
        if chain.mode == "always" {
            maximum = "∞"
        } else if let maxRetries = chain.maxRetries {
            maximum = String(maxRetries)
        } else {
            maximum = nil
        }
        let title = maximum.map { "\(label)（\(chain.retry)/\($0)）" } ?? "\(label)（\(chain.retry)）"
        let collapsed = seconds.map { " · \($0)s" }
        let delay = chain.delayMs.map { "重试延迟：\(Int($0.rounded()))毫秒" }
        let failure = localizedFailure(code: chain.failureCode, message: chain.failureMessage)
        let failed: Bool
        if chain.failureCode == "EMPTY_RESPONSE" {
            failed = false
        } else {
            failed = chain.confirmedFailed == true
        }
        let icon: String
        if chain.failureCode == "EMPTY_RESPONSE" {
            icon = "OfficialIcon-warning-outline"
        } else if failed {
            icon = "OfficialIcon-wifi-off-outline"
        } else {
            icon = "OfficialIcon-wifi-outline"
        }
        let maxNote = chain.maxRetries == nil && chain.mode != "always"
            ? "远端未提供重试上限，不显示 ∞" : nil
        let historyFailureNote = chain.updatedAt == nil && chain.phase == .started
            && chain.confirmedFailed == nil
            ? "历史缺少最后一步归属，不断言失败图标" : nil
        let note = maxNote ?? historyFailureNote
        return OfficialRetryViewState(label: label, title: title,
                                      collapsedSuffix: collapsed,
                                      delayDetail: delay,
                                      failureDetail: failure.map { "失败原因：\($0)" },
                                      iconAsset: icon, isRetrying: retrying,
                                      isFailed: failed, degradationNote: note)
    }
}

// MARK: - 时间线 DTO 与分组

struct OfficialToolRecord: Equatable, Identifiable {
    var step: ConversationActivityStep
    var startedAt: Date? = nil
    var order: Int = 0
    var id: String { step.id }
}

struct OfficialContextRecord: Equatable, Identifiable {
    let id: String
    var title: String
    var detail: String? = nil
}

struct OfficialReplyRecord: Equatable, Identifiable {
    let id: String
    let messageID: String
    let text: String
    let isFinal: Bool
}

struct OfficialTurnNotice: Equatable, Identifiable {
    enum Kind: String { case error, maxTokens, stopped, credential, quota }
    let id: String
    let kind: Kind
    let title: String?
    let detail: String?
    let code: String?
}

enum OfficialTurnEntry: Equatable {
    case reasoning(ConversationActivityStep)
    case tool(OfficialToolRecord)
    case retry(OfficialRetryChain)
    case reply(OfficialReplyRecord)
    case context(OfficialContextRecord)
    case notice(OfficialTurnNotice)
}

struct OfficialTurnTimeline: Equatable {
    var turn: Int?
    var startedAt: Date?
    var endedAt: Date?
    /// 原始终态 kind；nil 表示仍打开/未收口。forked 在这里仍保留，但展示走 completed 分支。
    var terminalKind: String?
    var isOpen: Bool
    var entries: [OfficialTurnEntry] = []
    var hasInterleavedInput: Bool = false
    /// 仅描述协议降级（例如远程历史同消息块顺序不可判定）；不参与伪造排序原因。
    var degradationNotes: [String] = []

    var isRunning: Bool { isOpen }
}

struct OfficialProcessGroup: Equatable, Identifiable {
    let id: String
    let turn: Int?
    var members: [OfficialTurnEntry]
    var closed: Bool
    var hasInterleavedInputBehind: Bool = false

    var summary: OfficialProcessSummary {
        OfficialProcessGroup.summarize(members)
    }

    static func summarize(_ members: [OfficialTurnEntry]) -> OfficialProcessSummary {
        var counts: [OfficialProcessCategory: Int] = [:]
        var firstSeen: [OfficialProcessCategory] = []
        var seenCallIDs = Set<String>()
        var runningCategory: OfficialProcessCategory?
        var runningDetail: String?
        var preparing = false
        var runningKey: (time: Date?, order: Int)?
        var contextCount = 0
        var nonContextCount = 0
        var latestRunningReasoning: String?

        for entry in members {
            switch entry {
            case .context:
                contextCount += 1
            case .reasoning(let step):
                let state = ConversationActivitySupport.normalizedState(step.state)
                if state == "running" || step.live {
                    if let text = step.reasoningText ?? step.summary, !text.isEmpty {
                        latestRunningReasoning = text
                    }
                }
            case .tool(let record):
                let callID = record.step.callID ?? record.step.id
                guard seenCallIDs.insert(callID).inserted else { continue }
                nonContextCount += 1
                let category = OfficialProcessCategory.forToolName(record.step.name ?? "")
                if counts[category] == nil { firstSeen.append(category) }
                counts[category, default: 0] += 1
                let phase = OfficialToolPresentation.phase(record.step.state)
                if phase == .running || phase == .preparing {
                    let candidate: (time: Date?, order: Int) = (record.startedAt, record.order)
                    let wins: Bool
                    if let existing = runningKey {
                        if let newDate = candidate.time, let oldDate = existing.time {
                            wins = newDate > oldDate || (newDate == oldDate && candidate.order >= existing.order)
                        } else if candidate.time != nil {
                            wins = existing.time == nil
                        } else if existing.time != nil {
                            wins = false
                        } else {
                            wins = candidate.order >= existing.order
                        }
                    } else {
                        wins = true
                    }
                    if wins {
                        runningKey = candidate
                        runningCategory = category
                        preparing = phase == .preparing
                        runningDetail = OfficialToolDetail.summary(toolName: record.step.name, rawArgs: record.step.argsRaw)
                            ?? record.step.summary
                    }
                }
            default:
                break
            }
        }

        var ranked: [(category: OfficialProcessCategory, count: Int)] = []
        if nonContextCount == 0 && contextCount > 0 {
            ranked = [(.context, contextCount)]
        } else {
            var candidates: [(index: Int, category: OfficialProcessCategory, count: Int)] = []
            for (index, category) in firstSeen.enumerated() {
                guard let count = counts[category] else { continue }
                candidates.append((index: index, category: category, count: count))
            }
            candidates.sort { lhs, rhs in
                if lhs.count == rhs.count { return lhs.index < rhs.index }
                return lhs.count > rhs.count
            }
            var rankedCounts: [(category: OfficialProcessCategory, count: Int)] = []
            for candidate in candidates {
                rankedCounts.append((category: candidate.category, count: candidate.count))
            }
            ranked = rankedCounts
        }

        if runningCategory == nil, let reasoning = latestRunningReasoning {
            let paragraphs = reasoning.components(separatedBy: "\n")
                .map { $0.replacingOccurrences(of: "**", with: "") }
            let last = paragraphs.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
            let normalized = OfficialToolDetail.normalize(last)
            if !normalized.isEmpty { runningDetail = normalized }
        }

        return OfficialProcessSummary(counts: ranked,
                                      running: runningCategory,
                                      runningDetail: runningDetail,
                                      preparing: preparing)
    }
}

enum OfficialFlowItem: Equatable, Identifiable {
    case group(OfficialProcessGroup)
    case retry(OfficialRetryChain)
    case reply(OfficialReplyRecord)
    case notice(OfficialTurnNotice)

    var id: String {
        switch self {
        case .group(let group): return "group-\(group.id)"
        case .retry(let retry): return "retry-\(retry.id)"
        case .reply(let reply): return "reply-\(reply.id)"
        case .notice(let notice): return "notice-\(notice.id)"
        }
    }
}

struct OfficialTurnFlow: Equatable {
    let timeline: OfficialTurnTimeline
    let items: [OfficialFlowItem]
    /// 是否含可展示的过程内容（P0-B 预算）：init 构造完 items 后只遍历一次，避免每行 O(items) 重算。
    let hasProcessContent: Bool
    /// 远程历史过程步骤分页（官方 chat.loadOlder/loadingOlder/retryOlder）；本机恒为 false/nil。
    var olderStepsHasMore: Bool = false
    var olderStepsLoading: Bool = false
    var olderStepsError: String? = nil

    init(timeline: OfficialTurnTimeline) {
        self.timeline = timeline
        var items: [OfficialFlowItem] = []
        var pending: [OfficialTurnEntry] = []
        var groupOrdinal = 0

        func flush(closed: Bool) {
            guard !pending.isEmpty else { return }
            let firstID: String = {
                guard let first = pending.first else { return "" }
                switch first {
                case .reasoning(let step): return step.id
                case .tool(let record): return record.step.id
                case .context(let context): return context.id
                default: return ""
                }
            }()
            groupOrdinal += 1
            let group = OfficialProcessGroup(id: "\(timeline.turn.map(String.init) ?? "live")-\(groupOrdinal)-\(firstID)",
                                             turn: timeline.turn,
                                             members: pending,
                                             closed: closed)
            items.append(.group(group))
            pending.removeAll(keepingCapacity: true)
        }

        for entry in timeline.entries {
            switch entry {
            case .reasoning, .tool, .context:
                pending.append(entry)
            case .retry(let retry):
                flush(closed: true)
                items.append(.retry(retry))
            case .reply(let reply):
                flush(closed: true)
                items.append(.reply(reply))
            case .notice(let notice):
                flush(closed: true)
                items.append(.notice(notice))
            }
        }
        flush(closed: !timeline.isOpen)
        self.items = items
        var hasContent = false
        for item in items {
            switch item {
            case .group(let group):
                if !group.members.isEmpty { hasContent = true }
            case .retry, .notice:
                hasContent = true
            case .reply:
                break
            }
            if hasContent { break }
        }
        self.hasProcessContent = hasContent
    }

    var alwaysOpen: Bool {
        timeline.isOpen || OfficialTurnDisplay.isFailureKind(timeline.terminalKind) || timeline.hasInterleavedInput
    }

    /// 与 ChatView 的 assistant 消息顺序对齐：segments[i] 是第 i 条 assistant 消息之前的过程项，最后一段是尾部。
    func processSegments(forReplyMessageIDs ids: [String]) -> [[OfficialFlowItem]] {
        var buckets = Array(repeating: [OfficialFlowItem](), count: ids.count + 1)
        var bucket = 0
        for item in items {
            if case .reply(let reply) = item {
                if let index = ids.firstIndex(of: reply.messageID) {
                    bucket = max(bucket, index + 1)
                }
                continue
            }
            if bucket < buckets.count { buckets[bucket].append(item) }
        }
        return buckets
    }

    func finalReplyMessageID() -> String? {
        for item in items.reversed() {
            if case .reply(let reply) = item, reply.isFinal { return reply.messageID }
        }
        return nil
    }
}
