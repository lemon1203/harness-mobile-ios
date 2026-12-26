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

/// 统一执行步骤（工具/思考）：`kind` 为 "tool" / "think" / 其它。
struct ConversationActivityStep: Equatable {
    var kind: String
    var name: String?
    var summary: String?
    var state: String?
    var callID: String?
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

    var isEmpty: Bool {
        tools.isEmpty && steps.isEmpty && (reasoningText?.isEmpty ?? true)
    }
}

/// 元数据页脚：同一 turn 只在最终正文行显示一次，避免中间工具行重复刷屏。
struct ConversationMetadata: Equatable {
    var presentedFiles: [String] = []
    var producedFiles: [String] = []
    var fileChanges: [String] = []
    var usageText: String? = nil
    var timingText: String? = nil
    var modelText: String? = nil
    var lifecycleText: String? = nil

    var isEmpty: Bool {
        presentedFiles.isEmpty && producedFiles.isEmpty && fileChanges.isEmpty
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
