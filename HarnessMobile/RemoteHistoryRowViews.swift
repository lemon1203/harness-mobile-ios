import Foundation
import SwiftUI

/// 远程只读历史中的单条时间线行：通过 `RemoteHistoryUIMapper` 转成本机同款共享展示组件，
/// 不再保留远程专用平行布局；未知块已并入统一消息行只读占位，不静默丢内容。
struct RemoteHistoryItemRow: View {
    let item: RemoteHistoryItem
    /// 仅同一 turn 最后一条带正文的助手行显示元数据，避免中间工具行重复。
    var showMetadata: Bool = true
    /// 由页面按 item.id 持有，轮询替换 items 时不重置用户展开/折叠选择。
    @Binding var choice: Bool?
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        let row = RemoteHistoryUIMapper.row(for: item, showMetadata: showMetadata)
        ConversationRowView(row: row, activityChoice: $choice, activityBackend: .remote)
            .environmentObject(settings)
    }
}
