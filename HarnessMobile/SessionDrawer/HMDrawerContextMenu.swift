import Foundation
import SwiftUI
import UIKit

/// 唯一抽屉的动作定义：本机沿用现有真实能力；远程仅本地标签 / 复制 ID / 刷新 / 归档行取消归档，不发写请求。
enum HMDrawerAction: String, Equatable {
    case pin
    case rename
    case tags
    case alerts
    case fork
    case copyID
    case exportLog
    case archive
    case unarchive
    case refresh
    case trash
    case permanentDelete

    var title: String {
        switch self {
        case .pin: return "置顶会话"
        case .rename: return "重命名"
        case .tags: return "标签"
        case .alerts: return "任务提醒"
        case .fork: return "分叉会话"
        case .copyID: return "复制会话 ID"
        case .exportLog: return "导出运行日志"
        case .archive: return "归档会话"
        case .unarchive: return "取消归档"
        case .refresh: return "刷新远程会话"
        case .trash: return "移入回收站"
        case .permanentDelete: return "彻底删除"
        }
    }

    var symbol: String {
        switch self {
        case .pin: return "pin"
        case .rename: return "square.and.pencil"
        case .tags: return "tag"
        case .alerts: return "bell"
        case .fork: return "arrow.triangle.branch"
        case .copyID: return "doc.on.doc"
        case .exportLog: return "square.and.arrow.up"
        case .archive: return "archivebox"
        case .unarchive: return "arrow.up.bin"
        case .refresh: return "arrow.clockwise"
        case .trash: return "trash"
        case .permanentDelete: return "trash.fill"
        }
    }

    var isDestructive: Bool { self == .permanentDelete }
}

@ViewBuilder
func hmDrawerMenuItems(for row: HMDrawerRow,
                       perform: @escaping (HMDrawerAction, HMDrawerRow) -> Void) -> some View {
    if row.isArchived {
        if row.isRemote {
            Button { perform(.tags, row) } label: { Label("标签", systemImage: "tag") }
            Button { perform(.alerts, row) } label: { Label("任务提醒", systemImage: "bell") }
            if row.canUnarchive {
                Divider()
                Button { perform(.unarchive, row) } label: { Label("取消归档", systemImage: "arrow.up.bin") }
                    .disabled(row.remoteWritesDisabled)
            }
            Divider()
            Button { perform(.copyID, row) } label: { Label("复制会话 ID", systemImage: "doc.on.doc") }
        } else {
            Button { perform(.tags, row) } label: { Label("标签", systemImage: "tag") }
            Button { perform(.alerts, row) } label: { Label("任务提醒", systemImage: "bell") }
            Divider()
            if row.canUnarchive {
                Button { perform(.unarchive, row) } label: { Label("取消归档", systemImage: "arrow.up.bin") }
                Divider()
            }
            Button { perform(.copyID, row) } label: { Label("复制会话 ID", systemImage: "doc.on.doc") }
        }
    } else if row.isRemote {
        Button { perform(.tags, row) } label: { Label("标签", systemImage: "tag") }
        Button { perform(.alerts, row) } label: { Label("任务提醒", systemImage: "bell") }
        if row.canPin || row.canRename || row.canFork {
            Divider()
            if row.canPin {
                Button {
                    perform(.pin, row)
                } label: {
                    Label(row.pinned ? "取消置顶" : "置顶会话",
                          systemImage: row.pinned ? "pin.fill" : "pin")
                }
                .disabled(row.remoteWritesDisabled)
            }
            if row.canRename {
                Button { perform(.rename, row) } label: { Label("重命名", systemImage: "square.and.pencil") }
                    .disabled(row.remoteWritesDisabled)
            }
            if row.canFork {
                Button { perform(.fork, row) } label: { Label("分叉会话", systemImage: "arrow.triangle.branch") }
                    .disabled(row.remoteWritesDisabled)
            }
        }
        Divider()
        Button { perform(.copyID, row) } label: { Label("复制会话 ID", systemImage: "doc.on.doc") }
        Button { perform(.refresh, row) } label: { Label("刷新远程会话", systemImage: "arrow.clockwise") }
        if row.canArchive {
            Divider()
            Button { perform(.archive, row) } label: { Label("归档会话", systemImage: "archivebox") }
                .disabled(row.remoteWritesDisabled)
        }
    } else if row.isRemoteReadOnly {
        Button { perform(.tags, row) } label: { Label("标签", systemImage: "tag") }
        Button { perform(.alerts, row) } label: { Label("任务提醒", systemImage: "bell") }
        Divider()
        Button { perform(.copyID, row) } label: { Label("复制会话 ID", systemImage: "doc.on.doc") }
        Button { perform(.refresh, row) } label: { Label("刷新远程会话", systemImage: "arrow.clockwise") }
    } else {
        if row.canPin {
            Button {
                perform(.pin, row)
            } label: {
                Label(row.pinned ? "取消置顶" : "置顶会话",
                      systemImage: row.pinned ? "pin.fill" : "pin")
            }
        }
        if row.canRename {
            Button { perform(.rename, row) } label: { Label("重命名", systemImage: "square.and.pencil") }
        }
        Button { perform(.tags, row) } label: { Label("标签", systemImage: "tag") }
        Button { perform(.alerts, row) } label: { Label("任务提醒", systemImage: "bell") }
        if row.canFork {
            Button { perform(.fork, row) } label: { Label("分叉会话", systemImage: "arrow.triangle.branch") }
        }
        if row.hasContextMenu {
            Divider()
            Button { perform(.copyID, row) } label: { Label("复制会话 ID", systemImage: "doc.on.doc") }
            Button { perform(.exportLog, row) } label: { Label("导出运行日志", systemImage: "square.and.arrow.up") }
            Divider()
            Button { perform(.archive, row) } label: { Label("归档会话", systemImage: "archivebox") }
            Divider()
            Group {
                Button { perform(.trash, row) } label: {
                    Label("移入回收站", systemImage: "trash")
                }
                .disabled(row.deleteDisabled)
                Button(role: .destructive) { perform(.permanentDelete, row) } label: {
                    Label("彻底删除", systemImage: "trash.fill")
                }
                .disabled(row.deleteDisabled)
            }
        }
    }
}
