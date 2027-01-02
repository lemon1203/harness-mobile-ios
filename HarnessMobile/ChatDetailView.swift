import SwiftUI
import UIKit
import Combine

/// ConversationStore 由根页稳定持有。正文和输入栏仍读完整 store，导航只订阅标题、交互和会话身份。
@MainActor
private final class HMLocalChatShell: ObservableObject {
    private struct Navigation: Equatable {
        let id: String?
        let generation: Int
    }

    let store: ConversationStore
    let objectWillChange: AnyPublisher<Void, Never>

    init(store: ConversationStore) {
        self.store = store
        // 这两个字段本身不是 @Published；每次 detach 之后都会同步发布发送/审批状态。
        let navigation = store.objectWillChange
            .map { Navigation(id: store.currentSessionID, generation: store.localNavigationGeneration) }
            .prepend(Navigation(id: store.currentSessionID, generation: store.localNavigationGeneration))
        objectWillChange = Publishers.MergeMany([
            navigation.shellChanges(),
            store.$currentTitle.shellChanges(),
            store.$isReady.shellChanges(),
            store.$isSending.shellChanges(),
            store.$pendingApproval.map { $0 != nil }.shellChanges(),
            store.$workspaces.shellChanges()
        ]).eraseToAnyPublisher()
    }
}

struct ChatDetailView: View {
    @StateObject private var shell: HMLocalChatShell
    private var chat: ConversationStore { shell.store }
    var onOpenDrawer: (() -> Void)? = nil
    var onSelectSession: ((String) -> Void)? = nil
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var taskNotificationPreferences: TaskNotificationPreferences
    @Environment(\.dismiss) private var dismiss
    @State private var activeSheet: ChatDetailSheet?
    @State private var showModelSheet = false
    @StateObject private var notice = HMChatNoticeController()
    @State private var pendingJumpMessageID: UUID?
    @State private var turnJump = HMTurnJumpCoordinator()
    @State private var turnJumpError: String?
    /// 顶部渐进模糊滚动揭示单源：同时传给 ChatView 内的滚动桥与顶部背板（只有背板订阅）。
    @State private var headerReveal = HMChatHeaderReveal()

    init(chat: ConversationStore, onOpenDrawer: (() -> Void)? = nil, onSelectSession: ((String) -> Void)? = nil) {
        _shell = StateObject(wrappedValue: HMLocalChatShell(store: chat))
        self.onOpenDrawer = onOpenDrawer
        self.onSelectSession = onSelectSession
    }

    private enum ChatDetailSheet: Identifiable, Equatable {
        case workbench
        case turnNavigation
        case sessionInfo
        case mode

        var id: String {
            switch self {
            case .workbench: return "workbench"
            case .turnNavigation: return "turnNavigation"
            case .sessionInfo: return "sessionInfo"
            case .mode: return "mode"
            }
        }
    }

    var body: some View {
        let _ = taskNotificationPreferences.masterEnabled
        ZStack(alignment: .top) {
            HMBackdrop()
            ChatView(
                store: chat,
                onOpenModePanel: { presentSheet(.mode) },
                onOpenModelPanel: { showModelSheet = true },
                onShowNotice: { notice.show($0, tone: $1) },
                topContentInset: 56,
                jumpMessageID: $pendingJumpMessageID,
                turnJump: turnJump,
                emptyHistoryStatus: { localEmptyHistoryStatus },
                externalPanelPresented: showModelSheet,
                headerSheetPresented: activeSheet != nil || turnJumpError != nil,
                headerReveal: headerReveal
            )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HMChatHeaderBackdrop(reveal: headerReveal)
            chatHeader
            HMChatNoticeOverlay(notice: notice.notice, topInset: 58)
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onDisappear { resetSessionPresentation() }
        .onChange(of: chat.localNavigationGeneration) { _, _ in resetSessionPresentation() }
        .onChange(of: chat.currentSessionID) { _, _ in resetSessionPresentation() }
        .sheet(item: $activeSheet, onDismiss: { turnJump.sheetDidDismiss() }) { sheet in
            chatDetailSheetContent(sheet)
                // 交互下滑判定关闭后 activeSheet 先变 nil：信息页据此冻结 detent 回写/暂停运行中环。
                .environment(\.hmSheetDismissing, activeSheet == nil)
        }
        .sheet(isPresented: $showModelSheet) {
            ModelPanelView(store: chat) {
                showModelSheet = false
            }
            .environment(\.hmSheetDismissing, !showModelSheet)
        }
        .alert("无法跳转到该轮", isPresented: Binding(get: { turnJumpError != nil }, set: { if !$0 { turnJumpError = nil } })) {
            Button("好", role: .cancel) { turnJumpError = nil }
        } message: {
            Text(turnJumpError ?? "")
        }
    }

    private var localEmptyHistoryStatus: HMEmptyHistoryStatus {
        guard let id = chat.currentSessionID, chat.lastSnapshotAppliedSessionID != id else { return .ready }
        // 关掉错误横幅不等于又开始读历史。导航切换的空隙也不要展示上一会话的欢迎选项。
        guard chat.errorText?.isEmpty != false else { return .placeholder }
        if let opening = chat.openingFollow, opening.subscription.sessionID == id, !opening.task.isCancelled {
            return .loading
        }
        return chat.activeFollowSessionID == id && chat.followTask?.isCancelled == false ? .loading : .placeholder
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

    /// 空闲副行只显示当前会话真实所属的工作区名；默认工作区视为无项目，统一回退「当前会话」。
    private var localWorkspaceName: String? {
        guard let id = chat.currentSessionID,
              let rawTitle = chat.workspaces.first(where: { $0.sessionIds.contains(id) })?.title else {
            return nil
        }
        let matched = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return matched.isEmpty || matched == "默认工作区" ? nil : matched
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
            let sessionID = chat.currentSessionID
            let generation = chat.localNavigationGeneration
            HMChatSheetReader(store: chat) {
                TurnNavigationSheet(source: .local(chat.turnOutline)) { entry, _ in
                    guard chat.currentSessionID == sessionID, chat.localNavigationGeneration == generation else { return }
                    beginLocalTurnJump(entry)
                }
            }
        case .sessionInfo:
            HMChatSheetReader(store: chat) {
                HMSessionInfoSheet(model: localSessionInfoModel,
                                   actions: localSessionInfoActions,
                                   modelPanel: { AnyView(ModelPanelView(store: chat) { }) })
            }
        case .mode:
            HMPresetPicker(store: chat)
        }
    }

    private func presentSheet(_ sheet: ChatDetailSheet) {
        guard activeSheet == nil, !showModelSheet else { return }
        turnJump.cancel()
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        activeSheet = sheet
    }

    private func resetSessionPresentation() {
        turnJump.cancel()
        pendingJumpMessageID = nil
        turnJumpError = nil
        showModelSheet = false
        activeSheet = nil
        notice.clear()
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
            mediaRevision: HMSessionMediaRevision(sessionID: sessionID, content: chat.messagesRevision),
            permissionValue: chat.currentPermission,
            permissionName: chat.currentPermissionDisplayName,
            permissionOptions: chat.permissionOptions
        )
    }

    private var localSessionInfoActions: HMSessionInfoActions {
        let sessionID = chat.currentSessionID
        let navigation = chat.localNavigationGeneration
        let scope = SessionLocalScope.local
        var actions = HMSessionInfoActions()
        actions.mediaSource = { .local(chat.messages) }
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
                guard chat.currentSessionID == sessionID, chat.localNavigationGeneration == navigation else {
                    return .success(notice: nil, dismiss: false)
                }
                let row = chat.sessions.first(where: { $0.id == sessionID })
                if chat.isSending || row?.running == true {
                    return .failure("正在生成，请先停止后再分叉。")
                }
                guard let child = await chat.forkSession(id: sessionID) else {
                    let message = chat.errorText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return .failure(message.isEmpty ? "分叉失败" : message)
                }
                guard !Task.isCancelled, chat.currentSessionID == sessionID,
                      chat.localNavigationGeneration == navigation else { return .success(notice: nil, dismiss: false) }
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
            guard chat.currentSessionID == sessionID, chat.localNavigationGeneration == navigation else {
                return .success(notice: nil, dismiss: false)
            }
            guard chat.isReady else { return .failure("本机引擎尚未就绪，暂时无法切换权限。") }
            await chat.setPermission(value)
            guard !Task.isCancelled, chat.currentSessionID == sessionID, chat.localNavigationGeneration == navigation else {
                return .success(notice: nil, dismiss: false)
            }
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
        // 先撤销上一轮交给时间线的目标，利用 sheet 关闭阶段让旧泵停下，再解析新轮次。
        pendingJumpMessageID = nil
        let sessionID = chat.currentSessionID
        let navigation = chat.localNavigationGeneration
        let history = chat.historyGeneration
        turnJumpError = nil
        turnJump.stage(isCurrent: {
            chat.currentSessionID == sessionID && chat.localNavigationGeneration == navigation
                && chat.historyGeneration == history && activeSheet == nil && !showModelSheet
        }, resolve: { try await chat.jumpToTurn(entry) },
           onTarget: { pendingJumpMessageID = $0 },
           onError: { turnJumpError = $0 })
    }
}
