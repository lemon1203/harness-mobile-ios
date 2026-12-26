import Foundation
import SwiftUI

/// 远程只读历史中的单条时间线行：通过 `RemoteHistoryUIMapper` 转成本机同款共享展示组件，
/// 不再保留远程专用平行布局；未知块折叠在只读占位里，不静默丢内容。
struct RemoteHistoryItemRow: View {
    let item: RemoteHistoryItem
    /// 仅同一 turn 最后一条带正文的助手行显示元数据，避免中间工具行重复。
    var showMetadata: Bool = true
    /// 由页面按 item.id 持有，轮询替换 items 时不重置用户展开/折叠选择。
    @Binding var choice: Bool?
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        let row = RemoteHistoryUIMapper.row(for: item, showMetadata: showMetadata)
        VStack(alignment: .leading, spacing: 10) {
            ConversationRowView(row: row, activityChoice: $choice)
                .environmentObject(settings)
            if item.isMessage {
                RemoteUnknownBlocksView(blocks: item.unknownBlocks)
            }
        }
    }
}

private struct RemoteUnknownBlocksView: View {
    let blocks: [RemoteHistoryBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(blocks.indices, id: \.self) { blockIndex in
                let block = blocks[blockIndex]
                if case .unknown(let type, let text) = block {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("未支持的内容块 · \(type)")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(HMColor.textSecondary)
                        if let text, !text.isEmpty {
                            Text(text)
                                .font(.system(size: 11.5))
                                .foregroundStyle(HMColor.textSecondary)
                                .lineLimit(3)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
    }
}
