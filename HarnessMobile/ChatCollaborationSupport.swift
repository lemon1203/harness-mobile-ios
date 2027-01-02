import SwiftUI

/// 协作球/紧凑面板的纯展示规则与挂载几何：只读取真实投影，不写任何 store 状态，也不引入计时器。
/// 几何坐标全部来自 ChatView 已有的 `hmChatRoot` 实测（rootHeight 根高、composerTop 输入栏容器顶、columnTop 底部浮动列顶）。
/// v1.18 硬约束：球与面板永不超过顶部 header 下沿。球放不进 header 与底部列之间时 `orbBottomInset` 返回 nil，
/// 由 overlay 隐藏球并收起面板；面板可用高度只负责压缩已打开面板（可到 0），不作为球/已开面板的显示门槛。
struct ChatCollaborationAnchor: Equatable {
    var rootHeight: CGFloat = 0
    var composerTop: CGFloat = 0
    var columnTop: CGFloat = 0
    var topContentInset: CGFloat = 0

    /// 球底在根坐标中的基准位置：
    /// - 输入栏上方没有同列元素（`composerTop == columnTop`）时紧贴输入栏容器上方 2pt（AI Hub 的输入栏右上角球）；
    /// - 输入栏上方还有错误横幅 / 目标条 / todo / 命令提示 / slash 面板 / 待发条时，整球移到这些元素上方 2pt，
    ///   避免 44pt 球覆盖它们的右侧内容或右侧控件（例如错误横幅的关闭按钮）。
    private func baseBottomInRoot() -> CGFloat {
        if columnTop >= 0, composerTop - columnTop > 0.5 {
            return columnTop - ChatCollaborationLayout.orbGapAboveComposer
        }
        return composerTop - ChatCollaborationLayout.orbGapAboveComposer
    }

    /// 球底在根坐标中的最终位置：先按输入栏/底部列停靠，再按回底钮避让上移；
    /// 最终球顶必须 ≥ `topContentInset + orbHeaderMinGap`（不进入 header），球底必须在根高内。
    /// 锚点无效或球放不进 header 与底部列之间的可用区域时返回 nil（不猜、不显示）。
    private func orbBottomInRoot(backToBottomVisible: Bool) -> CGFloat? {
        guard rootHeight > 0, composerTop > 0, topContentInset >= 0 else { return nil }
        let bottom = baseBottomInRoot() - orbLift(backToBottomVisible: backToBottomVisible)
        let top = bottom - ChatCollaborationLayout.orbSize
        guard top >= topContentInset + ChatCollaborationLayout.orbHeaderMinGap,
              bottom > 0, bottom <= rootHeight else { return nil }
        return bottom
    }

    /// 球底距根底的距离；锚点无效或球放不下时返回 nil，overlay 据此隐藏球与面板。
    func orbBottomInset(backToBottomVisible: Bool) -> CGFloat? {
        guard let bottom = orbBottomInRoot(backToBottomVisible: backToBottomVisible) else { return nil }
        return rootHeight - bottom
    }

    /// 三条时间线路径的回底钮都占 [columnTop − 12 − 44, columnTop − 12]（trailing 14、44pt）：
    /// 球底若与其纵向相交，整球上移到回底钮上方 8pt，避免两个悬浮控件互相遮挡或抢手势。
    func orbLift(backToBottomVisible: Bool) -> CGFloat {
        guard backToBottomVisible, composerTop > 0, columnTop >= 0 else { return 0 }
        let aboveBackToBottom = columnTop - ChatCollaborationLayout.backToBottomBottomGap
            - ChatCollaborationLayout.backToBottomSize - ChatCollaborationLayout.orbBackToBottomGap
        return max(0, baseBottomInRoot() - aboveBackToBottom)
    }

    /// 面板最高 = 球顶到顶部 header 下沿之间的可用高度（扣除球与面板间距、header 安全间距），受 420pt 上限约束；
    /// 不保底抬高（不再用 max(150, available) 把面板顶进 header）；空间不足返回 0，已打开面板按 0 高度保留渲染
    /// （内容可滚动、编辑状态不丢）；panelMinHeight 仅用于“关闭态点球是否打开新面板”的门槛。
    func panelMaxHeight(backToBottomVisible: Bool) -> CGFloat {
        guard let bottom = orbBottomInRoot(backToBottomVisible: backToBottomVisible) else { return 0 }
        let orbTop = bottom - ChatCollaborationLayout.orbSize
        let available = orbTop - topContentInset
            - ChatCollaborationLayout.panelGap - ChatCollaborationLayout.panelHeaderMinGap
        return min(ChatCollaborationLayout.panelMaxHeight, max(0, available))
    }
}

/// 球体/面板尺寸、间距与分段大小（与 OpenCode Living Orb / AI Hub 参考图对齐后收敛到项目 44pt 触控规格）。
enum ChatCollaborationLayout {
    static let orbSize: CGFloat = 44
    static let orbTrailing: CGFloat = 14
    /// 球底与停靠基准（输入栏容器顶 / 底部列顶）之间的空隙：不压到输入栏控件（折叠态右上角是 mic/发送的相邻交互区）。
    static let orbGapAboveComposer: CGFloat = 2
    static let orbBackToBottomGap: CGFloat = 8
    static let backToBottomSize: CGFloat = 44
    /// 球顶距顶部 header 下沿的最小安全间距（v1.18 硬约束：球/面板永不超过 header 下沿）。
    static let orbHeaderMinGap: CGFloat = 8
    /// 三条时间线路径回底钮距底部列顶的间距（+Timeline/+NativeTimeline `bottomColumnGap + 12`、
    /// +UIKitTimeline `uikitBottomObstruction + 12`，在根坐标中同为 columnTop − 12）。
    static let backToBottomBottomGap: CGFloat = 12
    static let panelGap: CGFloat = 8
    /// 面板顶距顶部 header 下沿的最小安全间距（面板与球之间另有 panelGap）。
    static let panelHeaderMinGap: CGFloat = 8
    static let panelMaxWidth: CGFloat = 460
    static let panelMaxHeight: CGFloat = 420
    /// 从关闭态点球打开新面板所需的最低可用高度（不是保底高度）；已打开面板不因低于此值自动关闭，
    /// 球是否显示也只由有效球几何决定（orbBottomInset != nil）。
    static let panelMinHeight: CGFloat = 120
    static let panelCornerRadius: CGFloat = 22
    static let memberPageSize: Int = 6
    /// 紧凑面板字号（v1.18 规范记录）：输入字段统一 16（避免聚焦放大）；摘要值 13.5、成员副行/任务计数 12.5 等
    /// 作为紧凑面板专用 token 保留，不按常规页 14 副行基线大改视觉。
}

/// 面板进出/收起动画：Reduce Motion 只保留短淡入淡出；球的呼吸/旋转/涌浪由球体自身暂停。
enum ChatCollaborationMotion {
    static func panel(_ reduceMotion: Bool) -> Animation {
        return .easeOut(duration: reduceMotion ? 0.16 : 0.18)
    }
}

/// 真实计数口径（不补 0、不猜状态）：
/// 未完成共享任务 = pending / in_progress（blocked 由模型真实 ready=false 表达，仍属于这两个状态之一）；
/// completed 与已由解析层过滤的 deleted 不计；unknown 状态不冒充待办。
/// todo 只认真实非 completed 状态；目标存在只认 store.goal（complete 相已经在投影层隐藏）。
enum ChatCollaborationCounts {
    static func unfinishedSharedTasks(_ board: SharedTaskBoard?) -> Int {
        guard let board else { return 0 }
        return board.tasks.filter { $0.status == .pending || $0.status == .inProgress }.count
    }

    static func hasUnfinishedTodos(_ todos: [SessionTodoItem]) -> Bool {
        return todos.contains { $0.status != "completed" }
    }

    static func runningSubagents(_ entries: [AIHubSubagentEntry]) -> Bool {
        return entries.contains { $0.activity == "running" }
    }

    static func hasRunningSharedTask(_ board: SharedTaskBoard?) -> Bool {
        guard let board else { return false }
        return board.tasks.contains { $0.status == .inProgress && $0.ready != false }
    }

    /// 球右上角 6pt success 点：当前目标存在 / 有未完成 todo / 有未完成共享任务，全部来自真实投影。
    static func hasPendingWork(goal: SessionGoal?, todos: [SessionTodoItem], board: SharedTaskBoard?) -> Bool {
        return goal != nil || hasUnfinishedTodos(todos) || unfinishedSharedTasks(board) > 0
    }

    /// 面板汇总行的真实运行迹象：生成中，或目录已加载且有 running 成员，或共享任务有未被 ready=false 标阻塞的 in_progress。
    static func isRunning(isSending: Bool, entries: [AIHubSubagentEntry], directoryLoaded: Bool,
                          board: SharedTaskBoard?) -> Bool {
        if isSending { return true }
        if directoryLoaded, runningSubagents(entries) { return true }
        return hasRunningSharedTask(board)
    }
}

/// 共享任务行状态（只读展示）：completed 绿勾、in_progress 动态提示、pending 空心点、blocked 警告色、unknown 不冒充。
/// `blocked` 只由模型真实 `ready == false` 表达；`SharedTeamTask.Status` 没有独立 blocked 枚举，不伪造。
enum ChatCollaborationTaskMarker: Equatable {
    case completed, running, pending, blocked, unknown

    init(task: SharedTeamTask) {
        switch task.status {
        case .done:
            self = .completed
        case .inProgress:
            self = task.ready == false ? .blocked : .running
        case .pending:
            self = task.ready == false ? .blocked : .pending
        case .unknown:
            self = .unknown
        }
    }

    var label: String {
        switch self {
        case .completed: return "已完成"
        case .running: return "进行中"
        case .pending: return "待处理"
        case .blocked: return "已阻塞"
        case .unknown: return "状态未知"
        }
    }

    /// blocked 时优先用模型给出的真实 ready 文案（已阻塞 / 被依赖阻塞），其余用状态自身文案。
    static func text(for task: SharedTeamTask) -> String {
        let marker = ChatCollaborationTaskMarker(task: task)
        if marker == .blocked, let readiness = task.readinessLabel { return readiness }
        return marker.label
    }
}
