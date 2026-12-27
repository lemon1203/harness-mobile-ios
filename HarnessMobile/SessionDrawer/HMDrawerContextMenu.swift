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
        case .tags: return "标签…"
        case .alerts: return "任务提醒…"
        case .fork: return "分叉会话"
        case .copyID: return "复制会话 ID"
        case .exportLog: return "导出运行日志"
        case .archive: return "归档会话"
        case .unarchive: return "取消归档"
        case .refresh: return "刷新远程会话"
        case .trash: return "移入回收站"
        case .permanentDelete: return "彻底删除…"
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
            Button { perform(.tags, row) } label: { Label("标签…", systemImage: "tag") }
            Button { perform(.alerts, row) } label: { Label("任务提醒…", systemImage: "bell") }
            if row.canUnarchive {
                Divider()
                Button { perform(.unarchive, row) } label: { Label("取消归档", systemImage: "arrow.up.bin") }
                    .disabled(row.remoteWritesDisabled)
            }
            Divider()
            Button { perform(.copyID, row) } label: { Label("复制会话 ID", systemImage: "doc.on.doc") }
        } else {
            Button { perform(.tags, row) } label: { Label("标签…", systemImage: "tag") }
            Button { perform(.alerts, row) } label: { Label("任务提醒…", systemImage: "bell") }
            Divider()
            if row.canUnarchive {
                Button { perform(.unarchive, row) } label: { Label("取消归档", systemImage: "arrow.up.bin") }
                Divider()
            }
            Button { perform(.copyID, row) } label: { Label("复制会话 ID", systemImage: "doc.on.doc") }
        }
    } else if row.isRemote {
        Button { perform(.tags, row) } label: { Label("标签…", systemImage: "tag") }
        Button { perform(.alerts, row) } label: { Label("任务提醒…", systemImage: "bell") }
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
        Button { perform(.tags, row) } label: { Label("标签…", systemImage: "tag") }
        Button { perform(.alerts, row) } label: { Label("任务提醒…", systemImage: "bell") }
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
        Button { perform(.tags, row) } label: { Label("标签…", systemImage: "tag") }
        Button { perform(.alerts, row) } label: { Label("任务提醒…", systemImage: "bell") }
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
                    Label("彻底删除…", systemImage: "trash.fill")
                }
                .disabled(row.deleteDisabled)
            }
        }
    }
}

struct HMDrawerDeletePrompt: Identifiable {
    let id = UUID()
    let row: HMDrawerRow
}

struct HMDrawerNotice: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let isError: Bool
}

/// 本机长按动作执行器：与 ContentView 既有 0.35s 收起延迟、删除禁用规则保持一致。
@MainActor
final class HMDrawerLocalActionCoordinator: ObservableObject {
    @ObservedObject var chat: ConversationStore
    var onOpenChat: ((String) -> Void)?
    var onEditTags: ((HMDrawerRow) -> Void)?
    var onEditTaskNotifications: ((HMDrawerRow) -> Void)?

    @Published var renameTarget: HMDrawerRow?
    @Published var renameText = ""
    @Published var deletePrompt: HMDrawerDeletePrompt?
    @Published var deleteNotice: HMDrawerNotice?
    @Published var deleteInProgressID: String?

    private var actionToken = 0
    private var noticeToken = 0
    private var pendingActionTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?

    init(chat: ConversationStore, onOpenChat: ((String) -> Void)? = nil) {
        self.chat = chat
        self.onOpenChat = onOpenChat
    }

    func queue(_ action: HMDrawerAction, row: HMDrawerRow) {
        guard !row.isCachedOnly, deleteInProgressID == nil else { return }
        actionToken &+= 1
        let token = actionToken
        pendingActionTask?.cancel()
        pendingActionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !Task.isCancelled, token == self.actionToken else { return }
            self.execute(action, row: row)
        }
    }

    func execute(_ action: HMDrawerAction, row: HMDrawerRow) {
        switch action {
        case .pin:
            Task { await chat.setPinned(id: row.id, pinned: !row.pinned) }
        case .rename:
            renameText = row.title
            renameTarget = row
        case .tags:
            onEditTags?(row)
        case .alerts:
            onEditTaskNotifications?(row)
        case .fork:
            HMHaptics.tap()
            Task {
                if let child = await chat.forkSession(id: row.id) {
                    await chat.switchSession(child)
                    onOpenChat?(child)
                }
            }
        case .copyID:
            UIPasteboard.general.string = row.id
            HMHaptics.success()
        case .exportLog:
            Diagnostics.copyToPasteboard()
            HMHaptics.success()
        case .archive:
            HMHaptics.tap()
            Task { await chat.archiveSession(id: row.id) }
        case .unarchive:
            HMHaptics.tap()
            Task {
                do {
                    _ = try await chat.unarchiveSession(sessionId: row.id)
                    HMHaptics.success()
                    showNotice("已取消归档「\(row.title)」。", isError: false)
                } catch {
                    HMHaptics.error()
                    showNotice("取消归档失败：\(error.localizedDescription)", isError: true)
                }
            }
        case .refresh:
            Task { await chat.loadSessions() }
        case .trash:
            requestDelete(row, permanent: false)
        case .permanentDelete:
            requestDelete(row, permanent: true)
        }
    }

    func confirmRename() {
        if let target = renameTarget {
            Task { await chat.renameSession(id: target.id, title: renameText) }
        }
        renameTarget = nil
    }

    func confirmPermanentDelete() {
        guard let prompt = deletePrompt else { return }
        deletePrompt = nil
        Task { await performDelete(prompt.row, permanent: true) }
    }

    private func requestDelete(_ row: HMDrawerRow, permanent: Bool) {
        guard deleteInProgressID == nil else { return }
        if row.deleteDisabled {
            HMHaptics.warning()
            showNotice("该会话正在运行，请先停止后再删除。", isError: true)
            return
        }
        HMHaptics.tap()
        if permanent {
            deletePrompt = HMDrawerDeletePrompt(row: row)
        } else {
            Task { await performDelete(row, permanent: false) }
        }
    }

    private func performDelete(_ row: HMDrawerRow, permanent: Bool) async {
        guard deleteInProgressID == nil else { return }
        deleteInProgressID = row.id
        defer { deleteInProgressID = nil }
        do {
            if permanent {
                let outcome = try await chat.deleteSessionPermanently(id: row.id)
                if outcome.purged {
                    HMHaptics.success()
                    showNotice("已彻底删除「\(row.title)」，无法恢复。", isError: false)
                } else {
                    HMHaptics.warning()
                    let reason = outcome.purgeErrorMessage ?? "未知错误"
                    showNotice("已移入回收站，但彻底清除失败：\(reason)。条目仍在回收站中，可稍后重试。", isError: true)
                }
            } else {
                let outcome = try await chat.moveSessionToTrash(id: row.id)
                HMHaptics.success()
                showNotice("已将「\(outcome.title ?? row.title)」移入回收站（可恢复）。", isError: false)
            }
        } catch {
            HMHaptics.error()
            showNotice(error.localizedDescription, isError: true)
        }
    }

    private func showNotice(_ text: String, isError: Bool) {
        noticeToken &+= 1
        let token = noticeToken
        deleteNotice = HMDrawerNotice(text: text, isError: isError)
        if !isError {
            noticeTask?.cancel()
            noticeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(6))
                guard let self, !Task.isCancelled, token == self.noticeToken else { return }
                self.deleteNotice = nil
            }
        }
    }
}
