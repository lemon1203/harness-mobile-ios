import SwiftUI
import UIKit

internal struct RemoteSessionRowView: View {
    let profile: ConnectionProfile
    let row: RemoteSessionRow
    let remoteDrafts: RemoteChatDraftStore
    var onSwitchToLocal: (() -> Void)? = nil

    private var updatedText: String? {
        guard let updatedAt = row.updatedAt else { return nil }
        return Self.shortTimestamp(updatedAt)
    }

    private var accessibilityText: String {
        var parts = [row.title]
        if row.running { parts.append("正在运行") }
        if let updatedText { parts.append("更新于 \(updatedText)") }
        if let preview = row.preview { parts.append(preview) }
        return parts.joined(separator: "，")
    }

    var body: some View {
        return NavigationLink {
            RemoteChatView(profile: profile,
                           session: row,
                           drafts: remoteDrafts)
                .id(row.id)
        } label: {
            HMSidebarSessionRowContent(title: row.title) {
                if row.running {
                    Circle()
                        .fill(HMColor.success)
                        .frame(width: 7, height: 7)
                } else {
                    EmptyView()
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityText)
        }
        .buttonStyle(.plain)
    }

    private static func shortTimestamp(_ raw: Double) -> String {
        let seconds = raw > 100_000_000_000 ? raw / 1000 : raw
        let date = Date(timeIntervalSince1970: seconds)
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        if calendar.isDateInToday(date) {
            formatter.dateFormat = "今天 HH:mm"
        } else if calendar.isDateInYesterday(date) {
            formatter.dateFormat = "昨天 HH:mm"
        } else if calendar.component(.year, from: date) == calendar.component(.year, from: Date()) {
            formatter.dateFormat = "M月d日 HH:mm"
        } else {
            formatter.dateFormat = "yyyy年M月d日 HH:mm"
        }
        return formatter.string(from: date)
    }
}
