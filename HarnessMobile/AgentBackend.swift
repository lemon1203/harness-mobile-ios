import Foundation

/// 统一聊天状态层的后端身份：本机内嵌 DSH 与 AI Hub 直连电脑。
enum BackendKind: Equatable {
    case localDSH
    case aiHubDirect
}

/// 协议无关的能力位：View 只依据能力决定入口显隐/禁用，不猜测后端协议或版本。
struct AgentCapabilities: Equatable {
    var canSend: Bool = false
    var canStop: Bool = false
    var canRespondApproval: Bool = false
    var canRespondQuestion: Bool = false
    var canSelectModel: Bool = false
    var canEditGoal: Bool = false
    var canManageTeam: Bool = false
    var canOpenWorkbench: Bool = false
    var supportsLocalFileUpload: Bool = false
    var supportsSessionDelete: Bool = false
    var supportsSessionRename: Bool = false
    var supportsSessionArchive: Bool = false
    var supportsSessionFork: Bool = false
    /// 仅本机 DSH 界面：欢迎页里的工作区选择/新建工作区、输入栏附件入口、生成中排队/插话发送。
    var supportsLocalWorkspaceSetup: Bool = false
    /// 输入栏是否提供图片附件（拍照/相册）能力；当前远程与本机均支持图片。
    var supportsComposerAttachments: Bool = false
    /// 输入栏是否提供任意文件附件能力；本机复制到工作区 uploads/，远程上传到电脑端会话收件箱。
    var supportsFileAttachments: Bool = false
    var supportsBusySend: Bool = false
    /// 远程排队条动作（插件 `session/queue/update`）：撤回（remove）。
    var supportsBusyQueueCancel: Bool = false
    /// 远程排队条动作（插件 `session/queue/update`）：编辑（edit）与提前插话（steer）。
    var supportsBusyQueueEdit: Bool = false

    /// 本机 DSH 的完整能力预设（当前本机入口全部可用）。
    static let localDSH = AgentCapabilities(
        canSend: true,
        canStop: true,
        canRespondApproval: true,
        canRespondQuestion: true,
        canSelectModel: true,
        canEditGoal: true,
        canManageTeam: true,
        canOpenWorkbench: true,
        supportsLocalFileUpload: true,
        supportsSessionDelete: true,
        supportsSessionRename: true,
        supportsSessionArchive: true,
        supportsSessionFork: true,
        supportsLocalWorkspaceSetup: true,
        supportsComposerAttachments: true,
        supportsFileAttachments: true,
        supportsBusySend: true
    )

    /// 远程只读历史首版能力：仅读取/分页/手动刷新，所有写入口关闭。
    static let aiHubReadOnly = AgentCapabilities()

    /// AI Hub 直连可写档：可发送文本/图片/文件附件、可停止、可作答审批与提问；
    /// 插件 `session/send` 已支持 `mode=queue|steer`，故生成中排队/插话同样可用（不支持本地专属 UI）。
    static let aiHubWritable = AgentCapabilities(
        canSend: true,
        canStop: true,
        canRespondApproval: true,
        canRespondQuestion: true,
        // 插件 `POST /api/mobile/v1/session/goal`（input 档）支持 pause/resume/edit/clear（无 complete）。
        canEditGoal: true,
        supportsComposerAttachments: true,
        supportsFileAttachments: true,
        supportsBusySend: true,
        supportsBusyQueueCancel: true,
        supportsBusyQueueEdit: true
    )
}

/// 统一后端协议（第 2 批第一刀只定义身份与能力，命令面在后续批次扩展）。
@MainActor
protocol AgentBackend: AnyObject {
    var kind: BackendKind { get }
    var capabilities: AgentCapabilities { get }
}

/// 本机 DSH 后端适配器：只暴露身份与能力，不持有 DSH RPC 逻辑。
@MainActor
final class LocalDSHBackend: AgentBackend {
    let kind: BackendKind = .localDSH
    let capabilities: AgentCapabilities = .localDSH
}
