import Foundation
import UIKit
import SwiftUI

/// 协议无关的聊天展示模型（第 1 批只覆盖渲染，不触碰 ConversationStore/ConversationStore 状态层）。
/// 本机 `ChatMessage`/`ActivityItem` 与远程 `RemoteHistoryItem` 各自通过适配器映射到这些值类型。

enum ConversationRole: Equatable {
    case user
    case assistant
}

/// 统一图片/附件占位。本机可带 `uiImage`，远程统一显示只读占位（绝不访问未约定端点）。
struct ConversationImage: Identifiable, Equatable {
    let id: String
    var name: String?
    var mediaType: String?
    var width: Int?
    var height: Int?
    var bytes: Int?
    var uiImage: UIImage?
    var unavailable: Bool = false
    var placeholderText: String? = nil
    /// 本机图片尚未读到 data 或读取失败，需展示本机专用加载/不可用占位；远程只读占位不使用此标记。
    var localLoading: Bool = false
}

/// 统一工具调用卡：本机 ActivityItem 与远程 tool-call 块映射到同一结构。
struct ConversationToolCall: Identifiable, Equatable {
    let id: String
    var name: String?
    var state: String?
    var detail: String?
    var argsRaw: String?
    var output: String?
    var phaseText: String?
    var imageCount: Int = 0
}

/// 一步详情里的文件变更（兼容 oldText/newText 与 added/removed/补丁文本等形状）。
struct ConversationFileDiff: Identifiable, Equatable {
    let id: String
    var path: String
    var oldText: String?
    var newText: String?
    var added: Int?
    var removed: Int?
    var changeText: String?

    static func parseList(_ raw: [JSONObject], idPrefix: String) -> [ConversationFileDiff] {
        raw.enumerated().compactMap { index, dict -> ConversationFileDiff? in
            guard !dict.isEmpty else { return nil }
            let rawPath = stringValue(dict["path"]) ?? stringValue(dict["file"]) ?? stringValue(dict["filename"]) ?? ""
            let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayPath = path.isEmpty ? "变更 \(index + 1)" : path
            let oldText = stringValue(dict["oldText"]) ?? stringValue(dict["old"]) ?? stringValue(dict["old_string"]) ?? stringValue(dict["before"])
            let newText = stringValue(dict["newText"]) ?? stringValue(dict["new"]) ?? stringValue(dict["new_string"]) ?? stringValue(dict["after"])
            let addedParsed = countValue(dict["added"]) ?? countValue(dict["addedLines"]) ?? countValue(dict["additions"])
            let removedParsed = countValue(dict["removed"]) ?? countValue(dict["removedLines"]) ?? countValue(dict["deletions"])
            var changeText = stringValue(dict["diff"]) ?? stringValue(dict["patch"]) ?? stringValue(dict["text"])
            if changeText == nil {
                let addedLines = stringArrayValue(dict["addedLines"]) ?? stringArrayValue(dict["added"])
                let removedLines = stringArrayValue(dict["removedLines"]) ?? stringArrayValue(dict["removed"])
                if addedLines != nil || removedLines != nil {
                    var lines: [String] = []
                    if let removedLines { lines.append(contentsOf: removedLines.map { "- \($0)" }) }
                    if let addedLines { lines.append(contentsOf: addedLines.map { "+ \($0)" }) }
                    if !lines.isEmpty { changeText = lines.joined(separator: "\n") }
                }
            }
            let added = addedParsed ?? stringArrayValue(dict["addedLines"])?.count ?? stringArrayValue(dict["added"])?.count
            let removed = removedParsed ?? stringArrayValue(dict["removedLines"])?.count ?? stringArrayValue(dict["removed"])?.count
            guard oldText != nil || newText != nil || added != nil || removed != nil || changeText != nil else { return nil }
            return ConversationFileDiff(id: "\(idPrefix)diff-\(index)-\(displayPath)",
                                        path: displayPath,
                                        oldText: oldText,
                                        newText: newText,
                                        added: added,
                                        removed: removed,
                                        changeText: changeText)
        }
    }

    static func parseList(_ raw: Any?, idPrefix: String) -> [ConversationFileDiff] {
        guard let list = raw as? [JSONObject] else { return [] }
        return parseList(list, idPrefix: idPrefix)
    }

    private static func stringValue(_ raw: Any?) -> String? {
        guard let raw, !(raw is NSNull) else { return nil }
        return raw as? String
    }

    private static func countValue(_ raw: Any?) -> Int? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let list = raw as? [Any] { return list.count }
        if let number = raw as? NSNumber { return number.intValue }
        if let text = raw as? String, let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return value
        }
        return nil
    }

    private static func stringArrayValue(_ raw: Any?) -> [String]? {
        guard let list = raw as? [Any] else { return nil }
        let strings = list.compactMap { $0 as? String }
        return strings.isEmpty ? nil : strings
    }
}

/// 统一执行步骤（工具/思考）：身份 + 摘要 + 可内联或懒加载的详情。
struct ConversationActivityStep: Identifiable, Equatable {
    let id: String
    var kind: String
    var name: String?
    var summary: String?
    var state: String?
    var callID: String?
    var turn: Int? = nil
    var index: Int? = nil
    var seq: Int? = nil
    var resultSeq: Int? = nil
    /// 是否已经有可展示详情（本机内联折出，或远程已取回缓存）。
    var detailAvailable: Bool = false
    var detailLoading: Bool = false
    var detailError: String? = nil
    var canLoadDetail: Bool = false
    var reasoningText: String? = nil
    var argsRaw: String? = nil
    var output: String? = nil
    var errorText: String? = nil
    var diffs: [ConversationFileDiff] = []
    var truncated: Bool = false
    var live: Bool = false

    init(id: String? = nil,
         kind: String,
         name: String? = nil,
         summary: String? = nil,
         state: String? = nil,
         callID: String? = nil,
         turn: Int? = nil,
         index: Int? = nil,
         seq: Int? = nil,
         resultSeq: Int? = nil,
         detailAvailable: Bool = false,
         detailLoading: Bool = false,
         detailError: String? = nil,
         canLoadDetail: Bool = false,
         reasoningText: String? = nil,
         argsRaw: String? = nil,
         output: String? = nil,
         errorText: String? = nil,
         diffs: [ConversationFileDiff] = [],
         truncated: Bool = false,
         live: Bool = false) {
        self.id = id ?? Self.stableID(kind: kind, callId: callID, turn: turn, seq: seq, index: index)
        self.kind = kind
        self.name = name
        self.summary = summary
        self.state = state
        self.callID = callID
        self.turn = turn
        self.index = index
        self.seq = seq
        self.resultSeq = resultSeq
        self.detailAvailable = detailAvailable
        self.detailLoading = detailLoading
        self.detailError = detailError
        self.canLoadDetail = canLoadDetail
        self.reasoningText = reasoningText
        self.argsRaw = argsRaw
        self.output = output
        self.errorText = errorText
        self.diffs = diffs
        self.truncated = truncated
        self.live = live
    }

    /// 稳定步骤身份：工具优先 `tool:<callId>`；思考优先带 turn/seq/index 防同一轮多次思考块 index 重置冲突；
    /// 无 callId 的未知/工具步按 seq/index 兜底。
    static func stableID(kind: String, callId: String?, turn: Int?, seq: Int?, index: Int?) -> String {
        let normalizedKind = kind.lowercased() == "think" ? "think" : (kind.lowercased() == "tool" ? "tool" : kind)
        if normalizedKind == "tool", let callId, !callId.isEmpty {
            return "tool:\(callId)"
        }
        if normalizedKind == "think" {
            if let seq { return "think:\(turn ?? -1):\(seq):\(index ?? -1)" }
            return "think:\(turn ?? -1):\(index ?? -1)"
        }
        if let callId, !callId.isEmpty { return "tool:\(callId)" }
        return "\(normalizedKind):\(turn ?? -1):\(seq ?? -1):\(index ?? -1)"
    }

    var isThink: Bool { kind.lowercased() == "think" }
    var isRunning: Bool { state?.lowercased() == "running" }
}

/// 折叠活动组：默认展开由 `stayOpen` 判定，用户点击后的 `choice` 由视图按行 id 持有。
struct ConversationActivityGroup: Equatable {
    var tools: [ConversationToolCall] = []
    var steps: [ConversationActivityStep] = []
    var stepCount: Int = 0
    var stepsTruncated: Bool = false
    var reasoningText: String? = nil
    var lifecycleState: String? = nil
    /// 默认展开策略：进行中 / 出错 / 中止时为 true；已完成正常轮次为 false。
    var stayOpen: Bool = false
    /// 所属 wire 轮号（远程 turn-steps 分页与本地挂载都需要）。
    var turn: Int? = nil
    /// 远程“加载更早步骤”的在途/错误状态（数据层驱动；本地恒为 false/nil）。
    var stepsLoadingMore: Bool = false
    var stepsLoadError: String? = nil

    var isEmpty: Bool {
        let hasLegacy = !tools.isEmpty || !(reasoningText?.isEmpty ?? true)
        let hasLifecycle = !(lifecycleState?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return steps.isEmpty && !hasLegacy && !hasLifecycle && !stepsLoadingMore
    }
}

/// 远程元数据里的文件条目（展示/产出/改动）；只描述远端路径与标签，绝不当作本机可打开 URL。
struct ConversationMetadataFile: Identifiable, Equatable {
    enum Kind: String, Equatable {
        case presented
        case produced
        case changed
    }

    let id: String
    let path: String
    let kind: Kind
    var added: Int? = nil
    var removed: Int? = nil
}

/// 元数据页脚：同一 turn 只在最终正文行显示一次，避免中间工具行重复刷屏。
struct ConversationMetadata: Equatable {
    /// 远程文件卡数据（展示/产出/改动），由元数据页脚渲染为可点的文件卡。
    var files: [ConversationMetadataFile] = []
    var usageText: String? = nil
    var timingText: String? = nil
    var modelText: String? = nil
    var lifecycleText: String? = nil

    var isEmpty: Bool {
        files.isEmpty
            && usageText == nil && timingText == nil && modelText == nil && lifecycleText == nil
    }
}

/// 结构化行/系统提示行（compaction/retry/command/wake/turn-error 等，未知 kind 安全兜底）。
struct ConversationSystemRow: Equatable {
    let id: String
    var kind: String?
    var title: String
    var detail: String?
    var errorText: String?
    var state: String?
    var status: String?
    var iconName: String = "line.3.horizontal"
    var tint: ConversationTint = .secondary
}

/// 无法识别的消息内容块（远端新块类型）：只读兜底展示，不静默丢弃。
struct ConversationUnsupportedBlock: Equatable {
    let type: String
    let text: String?
}

enum ConversationTint: Equatable {
    case primary, secondary, success, warning, danger
}

/// 统一展示行：消息行或结构化行二选一。
enum ConversationRow: Identifiable {
    case message(ConversationMessageRow)
    case system(ConversationSystemRow)

    var id: String {
        switch self {
        case .message(let row): return row.id
        case .system(let row): return row.id
        }
    }
}

extension ConversationRow {
    var messageActivity: ConversationActivityGroup? {
        if case .message(let message) = self { return message.activity }
        return nil
    }
}

struct ConversationMessageRow {
    let id: String
    var role: ConversationRole
    var text: String = ""
    var images: [ConversationImage] = []
    var activity: ConversationActivityGroup? = nil
    var metadata: ConversationMetadata? = nil
    /// 未知/不支持的内容块：在正文下以只读占位展示（本机默认空）。
    var unsupportedBlocks: [ConversationUnsupportedBlock] = []
    var isStreaming: Bool = false
    /// 远程助手消息的顶层图片/工具结果图片以只读占位展示；本机旧行为不渲染助手图片，默认 false。
    var showsAssistantImages: Bool = false
    /// 仅本机聊天支持的操作（远程只读时为 nil）。
    var showsCopyAction: Bool = false
    var copied: Bool = false
    var onCopy: (() -> Void)? = nil
    var onOpenImage: ((ConversationImage) -> Void)? = nil
}
