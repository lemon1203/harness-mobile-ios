import Foundation
import SwiftUI

// MARK: - 过程步骤文本/摘要/状态口径（本机与远程共用）

enum ConversationActivitySupport {
    static func stringValue(_ raw: Any?) -> String? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let text = raw as? String { return text }
        if let number = raw as? NSNumber { return number.stringValue }
        return nil
    }

    static func intValue(_ raw: Any?) -> Int? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let number = raw as? NSNumber { return number.intValue }
        if let text = raw as? String { return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    static func boolValue(_ raw: Any?) -> Bool? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let value = raw as? Bool { return value }
        if let number = raw as? NSNumber { return number.boolValue }
        return nil
    }

    static func rawArgumentsString(_ raw: Any?) -> String? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let text = raw as? String { return text }
        if JSONSerialization.isValidJSONObject(raw),
           let data = try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return nil
    }

    static func errorText(_ raw: Any?) -> String? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let text = raw as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let dict = raw as? JSONObject {
            let message = (dict["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let code = (dict["code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let message, !message.isEmpty { return message }
            if let code, !code.isEmpty { return code }
        }
        return nil
    }

    /// 推理正文展示前剥掉模型签名块（与官方 mobile plugin 的 reasoningText 同口径）。
    static func reasoningText(_ raw: String?) -> String {
        let value = raw ?? ""
        guard !value.isEmpty else { return "" }
        let opening = "<signature>"
        if opening.hasPrefix(value) { return "" }
        guard value.hasPrefix(opening) else { return value }
        let closing = "</signature>"
        guard let end = value.range(of: closing, range: value.index(value.startIndex, offsetBy: opening.count)..<value.endIndex) else {
            return ""
        }
        var start = end.upperBound
        while start < value.endIndex {
            if value[start] == "\n" {
                start = value.index(after: start)
            } else if value[start] == "\r" {
                let next = value.index(after: start)
                if next < value.endIndex, value[next] == "\n" {
                    start = value.index(after: next)
                } else {
                    start = next
                }
            } else {
                break
            }
        }
        return String(value[start...])
    }

    static func firstLine(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let match = normalized.split(separator: "\n", omittingEmptySubsequences: false)
            .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        let line = match.map(String.init) ?? ""
        return line.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func clampSummary(_ raw: String, max: Int = 72) -> String {
        let value = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard value.count > max else { return value }
        return "\(value.prefix(max - 1))…"
    }

    static func reasoningSummary(_ raw: String?) -> String {
        clampSummary(firstLine(reasoningText(raw)))
    }

    static func parseArguments(_ rawArgs: String?) -> JSONObject {
        guard let rawArgs, let data = rawArgs.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? JSONObject else { return [:] }
        return object
    }

    private static func firstString(_ args: JSONObject, keys: [String]) -> String {
        for key in keys {
            if let value = args[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ""
    }

    private static func firstNonEmpty(_ args: JSONObject, groups: [[String]]) -> String {
        for keys in groups {
            let value = firstString(args, keys: keys)
            if !value.isEmpty { return value }
        }
        return ""
    }

    static func patchPaths(in raw: String) -> [String] {
        guard !raw.isEmpty else { return [] }
        var paths: [String] = []
        var seen = Set<String>()
        for line in raw.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            let text = String(line)
            var candidate: String?
            for prefix in ["*** Update File: ", "*** Add File: ", "*** Delete File: "] where text.hasPrefix(prefix) {
                candidate = String(text.dropFirst(prefix.count))
                break
            }
            if candidate == nil {
                if text.hasPrefix("+++ b/") || text.hasPrefix("+++ ") {
                    let value = String(text.dropFirst(text.hasPrefix("+++ b/") ? 6 : 4))
                    if value != "/dev/null" { candidate = value }
                }
            }
            guard let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
                  seen.insert(value).inserted else { continue }
            paths.append(value)
        }
        return paths
    }

    /// 一行工具摘要（对齐官方 step-index.toolStepSummary 的主要工具类别）。
    static func toolStepSummary(name: String?, rawArgs: String?) -> String {
        let args = parseArguments(rawArgs)
        let tool = (name ?? "").lowercased()
        switch tool {
        case "bash", "pwsh", "shell", "terminal", "terminal_send":
            return clampSummary(firstNonEmpty(args, groups: [["description"], ["command", "cmd"]]))
        case "write", "edit", "str_replace_editor", "read", "read_image":
            return clampSummary(firstNonEmpty(args, groups: [["file_path", "path"], ["description"]]))
        case "apply_patch":
            let patch = firstString(args, keys: ["input", "patch"])
            let paths = patchPaths(in: patch)
            if paths.isEmpty { return clampSummary(firstString(args, keys: ["description"])) }
            if paths.count <= 3 { return clampSummary(paths.joined(separator: "、")) }
            return clampSummary("\(paths.prefix(3).joined(separator: "、")) 等 \(paths.count) 个")
        case "grep", "glob":
            return clampSummary(firstNonEmpty(args, groups: [["pattern", "query"], ["path"]]))
        case "web_fetch":
            return clampSummary(firstString(args, keys: ["url"]))
        case "web_search":
            return clampSummary(firstString(args, keys: ["query", "q"]))
        default:
            return clampSummary(firstString(args, keys: ["description", "path", "file_path", "command", "query"]))
        }
    }

    static func normalizedState(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty else { return nil }
        switch value {
        case "running", "started", "scheduled", "in_progress": return "running"
        case "ok", "done", "completed", "success", "succeeded": return "ok"
        case "error", "failed", "failure": return "error"
        case "stopped", "aborted", "interrupted", "forked", "cancelled", "canceled": return "stopped"
        case "max-tokens": return "max-tokens"
        default: return value
        }
    }

    static func isFailureState(_ raw: String?) -> Bool {
        guard let state = normalizedState(raw) else { return false }
        return ["error", "stopped", "aborted", "interrupted", "failed", "max-tokens"].contains(state)
    }

    static func stateLabel(_ raw: String?) -> String? {
        guard let state = normalizedState(raw) else { return nil }
        switch state {
        case "running": return "进行中"
        case "ok": return "完成"
        case "error": return "出错"
        case "stopped": return "已中止"
        case "max-tokens": return "未完成"
        default: return raw
        }
    }

    static func stateTint(_ raw: String?) -> ConversationTint {
        guard let state = normalizedState(raw) else { return .secondary }
        switch state {
        case "running": return .primary
        case "ok": return .success
        case "error": return .danger
        case "stopped", "max-tokens": return .warning
        default: return .secondary
        }
    }

    static func stepIcon(_ step: ConversationActivityStep) -> String {
        if step.isThink { return step.isRunning ? "brain" : "lightbulb" }
        guard let name = step.name?.lowercased() else { return "wrench.and.screwdriver" }
        switch name {
        case "web_search", "web_fetch": return "globe"
        case "read", "read_image", "glob", "grep": return "doc.text.magnifyingglass"
        case "write", "edit", "apply_patch", "str_replace_editor": return "square.and.pencil"
        case "bash", "pwsh", "shell", "terminal", "terminal_send": return "terminal"
        case "subagent", "subagent_fork": return "person.2"
        default: return "wrench.and.screwdriver"
        }
    }
}

// MARK: - 共享动态摘要（运行中按当前步骤；完成按工具类别；出错/中止）

enum ConversationActivitySummary {
    /// 旧的工具/思考字段折叠成步骤，供旧映射器/旧宿主兼容；新数据直接使用 `steps`。
    static func resolvedSteps(_ activity: ConversationActivityGroup) -> [ConversationActivityStep] {
        if !activity.steps.isEmpty { return activity.steps }
        var out: [ConversationActivityStep] = []
        if let legacyReasoning = activity.reasoningText, !legacyReasoning.isEmpty {
            out.append(ConversationActivityStep(kind: "think",
                                                summary: ConversationActivitySupport.reasoningSummary(legacyReasoning),
                                                state: "ok",
                                                turn: activity.turn,
                                                detailAvailable: true,
                                                reasoningText: legacyReasoning))
        }
        for tool in activity.tools {
            let toolState = ConversationActivitySupport.normalizedState(tool.state)
            let name = tool.name
            let hasDetail = tool.argsRaw != nil || tool.output != nil
            let summary = tool.detail ?? tool.phaseText ?? ConversationActivitySupport.toolStepSummary(name: name, rawArgs: tool.argsRaw)
            out.append(ConversationActivityStep(kind: "tool",
                                                name: name,
                                                summary: summary.isEmpty ? nil : summary,
                                                state: toolState,
                                                callID: tool.id,
                                                turn: activity.turn,
                                                detailAvailable: hasDetail,
                                                argsRaw: tool.argsRaw,
                                                output: tool.output))
        }
        return out
    }

    static func stepCount(_ activity: ConversationActivityGroup, steps: [ConversationActivityStep]) -> Int {
        max(activity.stepCount, steps.count)
    }

    static func isRunning(_ activity: ConversationActivityGroup, steps: [ConversationActivityStep]) -> Bool {
        if let lifecycle = ConversationActivitySupport.normalizedState(activity.lifecycleState) {
            if lifecycle == "running" { return true }
            if ["ok", "error", "stopped", "max-tokens"].contains(lifecycle) { return false }
        }
        return steps.contains(where: { $0.isRunning })
    }

    static func isFailed(_ activity: ConversationActivityGroup, steps: [ConversationActivityStep]) -> Bool {
        guard !isRunning(activity, steps: steps) else { return false }
        if let lifecycle = ConversationActivitySupport.normalizedState(activity.lifecycleState) {
            if ["ok"].contains(lifecycle) { return false }
            if ConversationActivitySupport.isFailureState(lifecycle) { return true }
        }
        return steps.contains(where: { ConversationActivitySupport.isFailureState($0.state) })
    }

    static func text(for activity: ConversationActivityGroup, waitingApproval: Bool = false) -> String {
        let steps = resolvedSteps(activity)
        let count = stepCount(activity, steps: steps)
        if isRunning(activity, steps: steps) {
            let runningTitle = runningTitle(steps: steps, waitingApproval: waitingApproval)
            return "\(runningTitle) · \(count) 步"
        }
        if isFailed(activity, steps: steps) {
            return "分析未完成 · \(count) 步"
        }
        let toolCategories = orderedToolKeys(steps: steps)
        guard !toolCategories.isEmpty else {
            return "已完成分析 · \(count) 步"
        }
        let labels = toolCategories.prefix(3).map { doneLabel(for: $0) }
        guard let first = labels.first else { return "已完成分析 · \(count) 步" }
        var text = first
        let rest = labels.dropFirst().map { label -> String in
            label.hasPrefix("已") ? String(label.dropFirst()) : label
        }
        if !rest.isEmpty { text += "、" + rest.joined(separator: "、") }
        if toolCategories.count > 3 { text += "等" }
        return "\(text)，共 \(count) 步"
    }

    private static func runningTitle(steps: [ConversationActivityStep], waitingApproval: Bool) -> String {
        if waitingApproval { return "等待你的批准" }
        guard let step = steps.last(where: { $0.isRunning }) else { return "正在分析请求" }
        if step.isThink { return "正在思考" }
        let name = (step.name ?? "").lowercased()
        switch name {
        case "web_search": return "正在搜索网页"
        case "web_fetch": return "正在读取网页"
        case "read", "read_image": return "正在读取文件"
        case "glob", "grep": return "正在查找文件"
        case "write": return "正在编辑文件"
        case "edit", "apply_patch", "str_replace_editor": return "正在修改文件"
        case "bash", "pwsh", "shell", "terminal", "terminal_send": return "正在运行命令"
        case "":
            return "正在执行 · 工具"
        default:
            return "正在执行 · \(toolDisplayName(step.name ?? "工具"))"
        }
    }

    private static func processKey(for name: String) -> String {
        switch name.lowercased() {
        case "read": return "read"
        case "read_image": return "readImage"
        case "glob", "grep": return "search"
        case "write": return "write"
        case "edit", "apply_patch", "str_replace_editor": return "edit"
        case "bash", "pwsh", "shell", "terminal", "terminal_send": return "commands"
        case "web_search": return "webSearch"
        case "web_fetch": return "webFetch"
        case "subagent", "subagent_fork": return "subagents"
        case "todo_write", "todo_read": return "plan"
        case "ask_user_question": return "questions"
        default: return "tools"
        }
    }

    private static func orderedToolKeys(steps: [ConversationActivityStep]) -> [String] {
        var seen = Set<String>()
        var keys: [String] = []
        for step in steps where !step.isThink {
            let key = processKey(for: step.name ?? "")
            if seen.insert(key).inserted { keys.append(key) }
        }
        return keys
    }

    private static func doneLabel(for key: String) -> String {
        switch key {
        case "read": return "已读取文件"
        case "readImage": return "已读取图片"
        case "search": return "已查找文件"
        case "write": return "已写入文件"
        case "edit": return "已修改文件"
        case "commands": return "已执行命令"
        case "webSearch": return "已搜索网页"
        case "webFetch": return "已读取网页"
        case "subagents": return "已协调子智能体"
        case "plan": return "已更新计划"
        case "questions": return "已向用户提问"
        default: return "已调用工具"
        }
    }
}
