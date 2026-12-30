import Foundation
import SwiftUI

/// 本机 `ChatMessage` / `ActivityItem` → 协议无关统一展示行的薄适配器。
/// 只做字段映射，不触碰 ConversationStore 的 DSH RPC 与状态逻辑；渲染统一交给 `ConversationRowView`。

enum LocalChatUIMapper {
    /// 统一把真实 ChatImageAttachment 映射为共享行图片：本机与远程已加载像素都带 uiImage。
    static func conversationImages(from attachments: [ChatImageAttachment]) -> [ConversationImage] {
        attachments.map { attachment in
            ConversationImage(id: attachment.id,
                              name: attachment.name,
                              mediaType: attachment.mediaType,
                              width: attachment.width,
                              height: attachment.height,
                              bytes: attachment.bytes,
                              uiImage: attachment.data.flatMap { HMAttachmentThumbnail.image(for: $0, maxPixelSize: 640, cacheKey: attachment.id) },
                              unavailable: attachment.failed,
                              placeholderText: attachment.failed ? "图片不可用" : (attachment.isLoading ? "图片加载中…" : nil),
                              localLoading: attachment.isLoading)
        }
    }

    static func messageRow(_ message: ChatMessage,
                           isStreaming: Bool,
                           showsCopyAction: Bool,
                           copied: Bool,
                           onCopy: (() -> Void)?,
                           onOpenImage: ((ChatImageAttachment) -> Void)?) -> ConversationMessageRow {
        let images = conversationImages(from: message.images)
        let activity: ConversationActivityGroup? = if message.role == .tool {
            toolMessageActivity(message)
        } else {
            nil
        }
        let metadata: ConversationMetadata? = nil
        return ConversationMessageRow(id: message.id.uuidString,
                                      role: message.role == .user ? .user : .assistant,
                                      text: message.text,
                                      images: images,
                                      activity: activity,
                                      metadata: metadata,
                                      isStreaming: isStreaming,
                                      showsCopyAction: showsCopyAction && !isStreaming,
                                      copied: copied,
                                      onCopy: onCopy,
                                      onOpenImage: onOpenImage.map { handler in
                                          { image in
                                              guard let attachment = message.images.first(where: { $0.id == image.id }) else { return }
                                              handler(attachment)
                                          }
                                      })
    }

    private static func toolMessageActivity(_ message: ChatMessage) -> ConversationActivityGroup? {
        guard message.role == .tool, let name = message.toolName else { return nil }
        let state = toolState(message.toolStatus)
        let call = ConversationToolCall(id: message.toolCallId ?? message.id.uuidString,
                                        name: name,
                                        state: state,
                                        detail: message.toolDetail)
        return ConversationActivityGroup(tools: [call],
                                         stepCount: 1,
                                         stayOpen: state == "running" || state == "error")
    }

    private static func toolState(_ status: ChatMessage.ToolStatus?) -> String? {
        guard let status else { return nil }
        switch status {
        case .running: return "running"
        case .succeeded: return "ok"
        case .failed: return "error"
        }
    }
}
