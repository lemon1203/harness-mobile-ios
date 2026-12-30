import SwiftUI
import UIKit
import Combine

struct ChatDetailView: View {
    @ObservedObject var chat: ConversationStore
    var onOpenDrawer: (() -> Void)? = nil
    var onSelectSession: ((String) -> Void)? = nil
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var taskNotificationPreferences: TaskNotificationPreferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @State private var activeSheet: ChatDetailSheet?
    @State private var headerPanel: HMChatHeaderPanel?
    @State private var showModelSheet = false
    @State private var pendingPermissionChoice: PermissionOption?
    @State private var permissionActionToken = 0
    @State private var pendingPermission: PermissionOption?
    @State private var pendingInfoFollowUp: LocalSessionInfoFollowUp?
    @State private var infoFollowUpToken = 0
    @StateObject private var notice = HMChatNoticeController()
    @State private var pendingJumpMessageID: UUID?
    @State private var localTurnJumpTask: Task<Void, Never>?
    @State private var turnJumpError: String?

    private enum ChatDetailSheet: Identifiable, Equatable {
        case workbench
        case turnNavigation
        case sessionInfo

        var id: String {
            switch self {
            case .workbench: return "workbench"
            case .turnNavigation: return "turnNavigation"
            case .sessionInfo: return "sessionInfo"
            }
        }
    }

    private enum LocalSessionInfoFollowUp: Equatable {
        case model
    }

    var body: some View {
        let _ = taskNotificationPreferences.masterEnabled
        ZStack(alignment: .top) {
            HMBackdrop()
            ChatView(
                store: chat,
                onOpenModePanel: { openHeaderPanel(.mode) },
                onOpenPermissionPanel: { openHeaderPanel(.permission) },
                onOpenModelPanel: { showModelSheet = true },
                onShowNotice: { notice.show($0, tone: $1) },
                topContentInset: 56,
                jumpMessageID: $pendingJumpMessageID,
                externalPanelPresented: showModelSheet
            )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HMChatHeaderBackdrop()
            chatHeader
            HMChatNoticeOverlay(notice: notice.notice, topInset: 58)
            if let panel = headerPanel {
                Color.black.opacity(0.07)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { closeHeaderPanel() }
                    .transition(.opacity)
                    .zIndex(10)

                VStack(spacing: 0) {
                    headerPanelView(panel)
                }
                .contentShape(Rectangle())
                .padding(.top, 56)
                .frame(maxWidth: .infinity, alignment: .top)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                .zIndex(11)
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onDisappear {
            headerPanel = nil
            showModelSheet = false
            pendingInfoFollowUp = nil
            infoFollowUpToken &+= 1
            activeSheet = nil
            notice.clear()
            localTurnJumpTask?.cancel()
            localTurnJumpTask = nil
            pendingJumpMessageID = nil
            turnJumpError = nil
        }
        .sheet(item: $activeSheet, onDismiss: { handleSheetDismiss() }) { sheet in
            chatDetailSheetContent(sheet)
        }
        .sheet(isPresented: $showModelSheet) {
            ModelPanelView(store: chat) {
                showModelSheet = false
            }
        }
        .alert("无法跳转到该轮", isPresented: Binding(get: { turnJumpError != nil }, set: { if !$0 { turnJumpError = nil } })) {
            Button("好", role: .cancel) { turnJumpError = nil }
        } message: {
            Text(turnJumpError ?? "")
        }
        .confirmationDialog("切换权限模式？", isPresented: Binding(get: { pendingPermission != nil }, set: { if !$0 { pendingPermission = nil } }), titleVisibility: .visible) {
            if let option = pendingPermission {
                Button("确认切换到「\(option.name)」") {
                    let value = option.value
                    pendingPermission = nil
                    Task { await chat.setPermission(value) }
                }
                Button("取消", role: .cancel) { pendingPermission = nil }
            }
        } message: {
            Text("更高权限可能允许模型修改工作区之外的文件或执行更多操作，请确认。")
        }
    }

    // MARK: 标题胶囊锚定浮层（不参与页面 VStack 高度）

    @ViewBuilder
    private func headerPanelView(_ panel: HMChatHeaderPanel) -> some View {
        switch panel {
        case .mode:
            HMChatModePanel(store: chat) {
                closeHeaderPanel()
            }
        case .permission:
            HMChatPermissionPanel(
                options: chat.permissionOptions,
                selectedValue: chat.currentPermission,
                currentName: chat.currentPermissionDisplayName,
                onSelect: { option in
                    chooseHeaderPermission(option)
                },
                onClose: {
                    closeHeaderPanel()
                }
            )
        }
    }

    private func openHeaderPanel(_ panel: HMChatHeaderPanel) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            headerPanel = panel
        }
    }

    private func closeHeaderPanel() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            headerPanel = nil
        }
    }

    /// 权限浮层先收起，再把选项交给原 pendingPermissionChoice → handlePendingPermissionChoice 链路。
    /// 稍作延迟让 confirmationDialog 在浮层退场后呈现；token 丢弃过期回调，避免连点重入。
    private func chooseHeaderPermission(_ option: PermissionOption) {
        pendingPermissionChoice = option
        permissionActionToken &+= 1
        let token = permissionActionToken
        closeHeaderPanel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            guard token == permissionActionToken else { return }
            handlePendingPermissionChoice()
        }
    }

    private func handlePendingPermissionChoice() {
        guard let option = pendingPermissionChoice else { return }
        pendingPermissionChoice = nil
        if option.value == "danger-full-access" || option.value == "auto" {
            pendingPermission = option
        } else {
            Task { await chat.setPermission(option.value) }
        }
    }

    /// 统一三列 header（规范 3.1 / 3.1.1 / 3.1.3），右上为系统原生 Menu，不另画卡片。
    private var chatHeader: some View {
        HMChatHeader(store: chat,
                     onOpenDrawer: onOpenDrawer,
                     onDismiss: { dismiss() },
                     onOpenSessionInfo: { presentSheet(.sessionInfo) },
                     workspaceNameProvider: { localWorkspaceName },
                     idleFallbackName: "当前会话") {
            Section {
                Button("会话信息", systemImage: "info.circle") { presentSheet(.sessionInfo) }
                Button("轮次导航", systemImage: "list.bullet") { presentSheet(.turnNavigation) }
            }
            Section {
                Button("复制会话 ID", systemImage: "square.on.square") { copySessionID() }
            }
            if chat.isReady && chat.capabilities.canOpenWorkbench {
                Section {
                    Button("工作台", systemImage: "rectangle.3.group") { presentSheet(.workbench) }
                }
            }
        }
    }

    private var localWorkspaceName: String? {
        if let id = chat.currentSessionID,
           let matched = chat.workspaces.first(where: { $0.sessionIds.contains(id) })?.title,
           !matched.isEmpty { return matched }
        if let defaultID = chat.workspaceForNewSession,
           let matched = chat.workspaces.first(where: { $0.id == defaultID })?.title,
           !matched.isEmpty { return matched }
        if let first = chat.workspaces.first?.title, !first.isEmpty { return first }
        return nil
    }

    private func copySessionID() {
        guard let id = chat.currentSessionID, !id.isEmpty else {
            notice.show("当前会话尚未保存，暂无会话 ID", tone: .warning)
            return
        }
        UIPasteboard.general.string = id
        notice.show("已复制会话 ID", tone: .success)
    }

    // MARK: 会话信息 Sheet（标题胶囊点击）

    @ViewBuilder
    private func chatDetailSheetContent(_ sheet: ChatDetailSheet) -> some View {
        switch sheet {
        case .workbench:
            WorkbenchView(store: chat)
        case .turnNavigation:
            TurnNavigationSheet(source: .local(chat.turnOutline)) { entry, _ in
                beginLocalTurnJump(entry)
            }
        case .sessionInfo:
            HMSessionInfoSheet(model: localSessionInfoModel, actions: localSessionInfoActions)
        }
    }

    private func presentSheet(_ sheet: ChatDetailSheet) {
        infoFollowUpToken &+= 1
        pendingInfoFollowUp = nil
        headerPanel = nil
        activeSheet = sheet
    }

    private func handleSheetDismiss() {
        guard let followUp = pendingInfoFollowUp else { return }
        pendingInfoFollowUp = nil
        infoFollowUpToken &+= 1
        let token = infoFollowUpToken
        switch followUp {
        case .model:
            // 等会话信息 Sheet 完全收起后再打开模型 sheet，避免 presenting-while-dismissing。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                guard token == infoFollowUpToken else { return }
                showModelSheet = true
            }
        }
    }

    private var currentLocalSessionRow: SessionRow? {
        guard let id = chat.currentSessionID else { return nil }
        return chat.sessions.first(where: { $0.id == id })
    }

    private func localSessionLocation(row: SessionRow?, sessionID: String?) -> HMSessionInfoLocation {
        if let sessionID,
           let workspace = chat.workspaces.first(where: { $0.sessionIds.contains(sessionID) }) {
            let workspacePath = workspace.path.trimmingCharacters(in: .whitespacesAndNewlines)
            let cwd = row?.cwd?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let detail = workspacePath.isEmpty ? (cwd.isEmpty ? nil : cwd) : workspacePath
            return HMSessionInfoLocation(title: workspace.title, detail: detail)
        }
        if let raw = row?.cwd?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let name = URL(fileURLWithPath: raw).lastPathComponent
            return HMSessionInfoLocation(title: name.isEmpty ? "本机" : name, detail: raw)
        }
        if let defaultID = chat.workspaceForNewSession,
           let workspace = chat.workspaces.first(where: { $0.id == defaultID }) {
            return HMSessionInfoLocation(title: workspace.title,
                                         detail: workspace.path.isEmpty ? nil : workspace.path)
        }
        return HMSessionInfoLocation(title: "本机", detail: nil)
    }

    private var localSessionInfoModel: HMSessionInfoModel {
        let sessionID = chat.currentSessionID
        let row = currentLocalSessionRow
        let status: HMSessionInfoStatus
        if chat.pendingApproval != nil {
            status = .attention
        } else if chat.isSending || row?.running == true {
            status = .running
        } else {
            status = .idle
        }

        let hasSessionID = sessionID != nil
        let running = chat.isSending || row?.running == true
        let scope = SessionLocalScope.local
        let isPinned = sessionID.map { chat.pinnedSessionIDs.contains($0) } ?? false
        let isMuted = sessionID.map { taskNotificationPreferences.isSessionMuted(scope: scope, sessionID: $0) } ?? false
        let alwaysNotify = sessionID.map { taskNotificationPreferences.isSessionAlwaysNotify(scope: scope, sessionID: $0) } ?? false

        let canFork = hasSessionID && chat.capabilities.supportsSessionFork && !running
        let forkBlockedReason: String?
        if !hasSessionID {
            forkBlockedReason = "新会话保存后可分叉"
        } else if !chat.capabilities.supportsSessionFork {
            forkBlockedReason = "当前引擎不支持分叉会话"
        } else if running {
            forkBlockedReason = "正在生成，停止后可分叉并打开新会话"
        } else {
            forkBlockedReason = nil
        }

        let modelBlockedReason: String?
        if !chat.capabilities.canSelectModel {
            modelBlockedReason = "当前引擎不支持切换模型"
        } else if !chat.isReady {
            modelBlockedReason = "本机引擎尚未就绪，暂时无法切换模型"
        } else {
            modelBlockedReason = nil
        }

        let canTrash = hasSessionID && chat.capabilities.supportsSessionDelete
        let trashBlockedReason: String? = running ? "该会话正在运行，请先停止后再删除。" : nil
        let trimmedTitle = chat.currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        return HMSessionInfoModel(
            title: trimmedTitle.isEmpty ? "未命名会话" : trimmedTitle,
            status: status,
            location: localSessionLocation(row: row, sessionID: sessionID),
            isRemote: false,
            modelTitle: chat.selectedModel?.name ?? "尚未选择模型",
            modelBlockedReason: modelBlockedReason,
            canOpenModel: modelBlockedReason == nil,
            isPinned: isPinned,
            canPin: hasSessionID,
            pinBlockedReason: hasSessionID ? nil : "新会话保存后可置顶",
            canFork: canFork,
            forkBlockedReason: canFork ? nil : forkBlockedReason,
            isMuted: isMuted,
            alwaysNotify: alwaysNotify,
            canChangeNotification: hasSessionID,
            notificationMasterEnabled: taskNotificationPreferences.masterEnabled,
            canTrash: canTrash,
            trashBlockedReason: canTrash ? trashBlockedReason : nil,
            media: SessionMediaSnapshot(messages: chat.messages, isRemote: false),
            permissionValue: chat.currentPermission,
            permissionName: chat.currentPermissionDisplayName,
            permissionOptions: chat.permissionOptions
        )
    }

    private var localSessionInfoActions: HMSessionInfoActions {
        let sessionID = chat.currentSessionID
        let scope = SessionLocalScope.local
        var actions = HMSessionInfoActions()
        actions.openModel = { pendingInfoFollowUp = .model }
        if let sessionID {
            actions.togglePin = {
                let target = !chat.pinnedSessionIDs.contains(sessionID)
                await chat.setPinned(id: sessionID, pinned: target)
                let achieved = chat.pinnedSessionIDs.contains(sessionID)
                if achieved == target {
                    return .success(notice: target ? "已置顶该会话" : "已取消置顶", dismiss: false)
                }
                let message = chat.errorText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return .failure(message.isEmpty ? "置顶操作失败" : message)
            }
            actions.fork = {
                let row = chat.sessions.first(where: { $0.id == sessionID })
                if chat.isSending || row?.running == true {
                    return .failure("正在生成，请先停止后再分叉。")
                }
                guard let child = await chat.forkSession(id: sessionID) else {
                    let message = chat.errorText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return .failure(message.isEmpty ? "分叉失败" : message)
                }
                await chat.switchSession(child)
                guard chat.currentSessionID == child else {
                    let message = chat.errorText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return .failure(message.isEmpty ? "分叉已创建，但切换新会话失败" : message)
                }
                onSelectSession?(child)
                notice.show("已分叉并打开新会话", tone: .success)
                return .success(notice: nil, dismiss: true)
            }
            actions.setMuted = { muted in
                taskNotificationPreferences.setSessionMuted(muted, scope: scope, sessionID: sessionID)
            }
            actions.setAlwaysNotify = { enabled in
                taskNotificationPreferences.setSessionAlwaysNotify(enabled, scope: scope, sessionID: sessionID)
            }
            actions.trash = {
                let row = chat.sessions.first(where: { $0.id == sessionID })
                if chat.isSending || row?.running == true {
                    return .failure("该会话正在运行，请先停止后再删除。")
                }
                let fallbackTitle = row?.title ?? chat.currentTitle
                do {
                    let outcome = try await chat.moveSessionToTrash(id: sessionID)
                    let resolvedTitle = outcome.title ?? fallbackTitle
                    notice.show("已将「\(resolvedTitle)」移入回收站（可恢复）。", tone: .success)
                    return .success(notice: nil, dismiss: true)
                } catch {
                    return .failure(error.localizedDescription)
                }
            }
        }
        actions.setPermission = { value in
            guard chat.isReady else { return .failure("本机引擎尚未就绪，暂时无法切换权限。") }
            await chat.setPermission(value)
            if chat.currentPermission == value {
                let name = chat.permissionOptions.first(where: { $0.value == value })?.name ?? value
                return .success(notice: "已切换到「\(name)」", dismiss: false)
            }
            let message = chat.errorText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .failure(message.isEmpty ? "切换权限失败，请重试" : message)
        }
        return actions
    }

    private func beginLocalTurnJump(_ entry: TurnOutlineEntry) {
        localTurnJumpTask?.cancel()
        pendingJumpMessageID = nil
        turnJumpError = nil
        localTurnJumpTask = Task { @MainActor in
            do {
                let id = try await chat.jumpToTurn(entry)
                guard !Task.isCancelled else { return }
                pendingJumpMessageID = id
            } catch is CancellationError {
                return
            } catch let jumpError {
                guard !Task.isCancelled else { return }
                // 行点击先收起 sheet；等 dismiss 动画退出后再弹系统 alert，避免“presenting while dismissing”。
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                guard !Task.isCancelled else { return }
                turnJumpError = jumpError.localizedDescription
            }
        }
    }
}
