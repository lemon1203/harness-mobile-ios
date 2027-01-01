# UI 统一审计 A：聊天/会话页本机 vs 远程差异清单与布局建议

> 历史审计稿（build 107 基线）：行号/文件名可能已随后续拆分/删除漂移；当前事实以 `docs/ui-unification-audit.md` v1.13 与 `docs/source-map.md` 为准。


- 审计人：frontend-ios
- 日期：2026-12-30
- 基线：build 107，commit `62c65bb318a1f62a67b7a719a5725f8d21946d8a`；工作树含后续未提交文档/无代码改动，以下以**现行代码**为准。
- 审计口径：本机 = `ChatDetailView` + 泛型 `ChatView`（`store: ConversationStore`）；远程 = `RemoteChatView` + 泛型 `ChatView`（`store: RemoteConversationStore`）。用户要求「双端共用一套 UI；除本地独有或远程做不到（应补齐）外，控件/按钮/功能/文案/位置/行为必须一致；差异只能由 `AgentCapabilities`/权限门控表达，不造假按钮/假数据」（HANDOFF.md:83）。
- 分类：**A** = 双方能力都有但 UI/行为/文案/位置不一致；**B** = 本机独有合理保留；**C** = 能力缺失→隐藏/诚实占位/进功能 backlog（含远程缺口与本机提问卡缺口）；**D** = 已共享无差异。

## 1. 差异清单

| 编号 | 区域 | 子项 | 本机实现（文件:行 + 现象） | 远程实现（文件:行 + 现象） | 分类 | 用户可感知差异 | 统一建议（同位置同行为/能力位门控/隐藏/补能力） | 优先级 |
|---|---|---|---|---|---|---|---|---|
| A-01 | 顶部栏 | 左按钮行为 | `ChatDetailView.swift:221-230`：`line.3.horizontal`，有 `onOpenDrawer` 则打开抽屉，否则 `dismiss()` | `RemoteChatView.swift:209-212`：仅 `onOpenDrawer?()`，无 dismiss 回退 | A | 嵌套（无抽屉）场景本机可返回、远程无返回 | 统一为同一 `ChatHeader` 组件，dismiss 回退按导航环境注入，不按后端分叉 | P2 |
| A-02 | 顶部栏 | 标题胶囊 chevron | `ChatDetailView.swift:232-255`：标题后有 `chevron.down` | `RemoteChatView.swift:234,259-282`：`capsuleLabel(showsChevron: false)`，无 chevron | A | 同样的标题胶囊一个带下拉箭头、一个不带 | 统一 `capsuleLabel` 参数，双端同显同隐（推荐统一隐藏或统一显示） | P1 |
| A-03 | 顶部栏 | 状态副行文案 | `ChatDetailView.swift:58-64`：生成中且 `pendingApproval != nil` 为「等待你的批准」，空闲为「\(presetTitle) · \(model.name)」 | `RemoteChatView.swift:243-257`：生成中固定「正在生成」，空闲「\(preset) · \(model)」，缺省「远程会话」 | A | 审批等待态远程标题不提示；模型名/缺省文案不同 | 统一状态计算逻辑：生成中区分 `pendingApproval`/`pendingQuestion`，缺省统一「未命名会话」或「当前会话」 | P1 |
| A-04 | 顶部栏 | 右侧控件 | `ChatDetailView.swift:262-272`：`canOpenWorkbench` 时 `rectangle.3.group` 工作台按钮，否则 `Color.clear` 44×44 占位 | `RemoteChatView.swift:216-220`：`ellipsis`「更多远程操作」按钮 | A | 同一位置一个是工作台、一个是更多菜单；本机右侧可能空白 | 统一为右「更多」菜单；工作台改为菜单内一行，由 `capabilities.canOpenWorkbench` 门控；移除空占位 | P0 |
| A-05 | 顶部栏 | 菜单项 | `ChatDetailView.swift:281-301`：`headerMenuCard`＝选择模型 / Agent 权限（非 chat 模式）/ 轮次导航 | `RemoteChatView.swift:296-327`：`remoteMenuCard`＝轮次导航 / 刷新到最新 / 复制远程诊断 | A | 菜单内容完全不同；本机「选择模型/权限」远程找不到，远程「刷新/诊断」本机找不到 | 统一 `HMChatMenuCard`：公共项（选择模型、权限、轮次导航）同位置；「刷新到最新」「复制诊断」按远程能力位显示为菜单行；工作台按 `canOpenWorkbench` 显示 | P0 |
| A-06 | 顶部栏 | 容器宽度 | `ChatDetailView.swift:277`：`frame(maxWidth: 900)` | `RemoteChatView.swift:207-225`：`remoteRootHeader` 无 maxWidth 900 | A | 宽屏（iPad）上两侧 header 宽度不同 | 抽公共 header 容器统一 maxWidth/间距/字号 | P2 |
| A-07 | 顶部栏 | 嵌套呈现 toolbar | `ChatDetailView.swift:75,108-109`：`topContentInset: 56`、隐藏系统 toolbar | `RemoteChatView.swift:105-106,142-152`：`onOpenDrawer == nil` 时 `topContentInset: 0` + `.principal` sessionCapsule + trailing moreActionsButton | A | 同被 NavigationStack 包裹时，远程用系统 toolbar、本机用自绘 header | 统一由外层导航壳决定抽屉态/嵌套态，聊天页内部只保留一套 header | P2 |
| A-08 | 顶部栏 | 瞬时通知 | `ChatDetailView.swift:82-89,341-351`：`infoNotice` 成功绿、top 58、5s | `RemoteChatView.swift:114-121,393-401`：`composerPlaceholderNotice` info 蓝、top 62/8、3.2s | A | 同类操作提示样式/位置/时长不一致 | 统一单一 `HMNotice` 通道与显示时长，tone 由结果语义决定 | P2 |
| A-09 | 空态/首屏 | 空态主体 | `ChatView+EmptyState.swift:55-173`：`localWelcomeState`「Harness / 今天想做点什么？」+ 模式分段 + 工作区胶囊 + 建议任务 | `ChatView+EmptyState.swift:20-52`：`remoteEmptyState` 未就绪「正在读取远程会话历史…」，就绪「此会话暂无可见历史消息」 | A | 本机欢迎创作页、远程仅状态卡，视觉与引导完全不同 | 统一空态容器：可写端展示欢迎页 + 输入引导；只读/无创建能力端展示同一版式下的诚实空态卡，由 `canSend`/`supportsLocalWorkspaceSetup` 门控 | P0 |
| C-01 | 空态/首屏 | 远程新建会话入口 | `ContentView.swift:424-428` 无记录落本地草稿页；`AgentBackend.swift:57-64` 远程可写档 `startNewSession` 能力未开 | `RemoteConversationStore+ModelsPermissions.swift:375-379`：`startNewSession` no-op 返回 false；`ChatView+EmptyState.swift:20-52` 无新建按钮 | C | 远程 PC 一个会话都没有时，无「新建会话」入口/页面 | 若远程插件提供创建端点，补真实新建页；否则入口隐藏或诚实说明，不做假按钮 | P0 |
| B-01 | 空态/首屏 | 工作区选择/新建卡片 | `ChatView+EmptyState.swift:13,185-253`：工作区胶囊 + 单层玻璃卡片 + 添加工作区，由 `supportsLocalWorkspaceSetup` 门控（`AgentBackend.swift:47`） | 同能力位为 false，整块隐藏 | B | 仅本机可见的工作区管理，属本机沙盒目录专属 | 保留本机独有，严格由 `supportsLocalWorkspaceSetup` 门控 | P2 |
| C-02 | 空态/首屏 | 模式分段与建议任务 | `ChatView+EmptyState.swift:112-122,134-156,255-274`：Agent/聊天分段 + welcomeSuggestions 填草稿 | `RemoteConversationStore+ModelsPermissions.swift:253-255,267-277`：`agentPresets` 空、`selectedPreset="chat"`、`switchPreset` no-op | C | 本机欢迎页有模式/建议，远程空态没有 | 远程 host 支持 presets 后再统一显示；当前由 `agentPresets` 非空门控，隐藏而非假按钮 | P1 |
| D-01 | 顶部栏 | 三列骨架 + 胶囊点击 | `ChatDetailView.swift:80-81,219-279`：HMChatHeaderBackdrop + 三列 + 点胶囊 `presentSheet(.sessionInfo)` | `RemoteChatView.swift:111-113,207-225,228-240`：同 backdrop、同三列骨架、同 `presentRemoteSheet(.sessionInfo)` | D | 无（骨架与点击行为一致） | 维持共享骨架，收敛 A-01~A-07 差异 | — |
| D-02 | composer | 主体布局 | `ChatView.swift:13-24` 泛型 `ChatView<Store: ConversationStoreProtocol>`；`ChatView+Composer.swift:52-135` 同一 `HMComposerMorphLayout`/玻璃容器/按钮体系 | `RemoteChatView.swift:104-109` 复用同一 `ChatView(store: store)` | D | 无（代码级共用） | 保持泛型共用，所有差异只经 `AgentCapabilities` | — |
| A-10 | composer | 展开态 placeholder | `ChatView+Composer.swift:341-352`：四档文案，本机「发消息或创建任务，/ 调用指令，@ 文件或对话」 | 同文件 L346：可写远程「发消息、添加图片或文件…」；无附件能力才「发消息给远程 Agent…」 | A | 展开后提示文案不同 | 按能力位生成同一套文案矩阵（本地文件/远程文件/仅图片），不按后端名分叉 | P1 |
| A-11 | composer | 「+」附件菜单副标题/说明 | `ComposerAttachmentSheet.swift:72-89`：本机「复制到工作区 uploads/，可多选」 | 同文件 L74-79,84,88：`!supportsLocalFileUpload` 时「上传到电脑端会话收件箱」/「拍照与相册图片」 | A | 同一行文件说明不同（真实上传目标不同） | 保留能力位文案矩阵，但统一措辞模板（行标题/副标题/底部说明同一结构） | P1 |
| A-12 | composer | 文件发送时文本拼装 | `ChatView+Composer.swift:880-882,921-923`：`supportsLocalFileUpload` 时 `composedPromptText` 把 @路径 拼入 draft | 同条件为 false，直接发 draft；远程在 `importRemoteFiles`（L776-830）上传后另走消息体 | A | 带文件发送时用户看到的文本/附件表达不同 | 统一发送前的附件摘要展示与组装策略（由上传目标能力位决定） | P2 |
| A-13 | composer | 模型面板入口门控 | `ChatDetailView.swift:74`：`onOpenModelPanel: { showModelSheet = true }` 直接打开 | `RemoteChatView.swift:105,381-391,492-509`：检查在线/input/目录，失败弹 `composerPlaceholderNotice` | A | 点 composer 模型胶囊时远程多一层连接与权限检查、失败提示位置也不同 | 统一入口检查抽象（模型目录状态 + 权限门控），失败提示走统一 HMNotice 通道 | P1 |
| C-03 | composer | 生成中排队/插话 | `ChatView.swift:102-107`、`ChatView+Composer.swift:476-535,576-601,917-950`、`AgentBackend.swift:30,50`：忙发送按钮、busyModeChip、pendingBusyStrip | `AgentBackend.swift:57-64`、`RemoteConversationStore+HistoryTimeline.swift:552-554`、`RemoteConversationStore+SendDraft.swift:108-111`：`supportsBusySend=false`、`pendingBusySends=[]`、`busyEnterMode=.queue`，忙发送被拒 | C | 本机生成中可排队/插话，远程生成中只能停止等待 | 远程插件补齐排队/插话前保持能力位关闭，不显示假按钮 | P1 |
| C-04 | composer | 只读底栏 | `AgentBackend.swift:54` `.aiHubReadOnly`；`ChatView+Composer.swift:11-50` `remoteReadOnlyBar`「只读历史 · 来自电脑端会话」 | 同一 `ChatView` 能力位分支；`RemoteConversationStore+Lifecycle.swift:479-480` 离线/失败时切回只读能力 | C | 只读会话无输入框，诚实说明（本机无只读档） | 合规的能力位门控占位；文案模板与空态统一 | P2 |
| D-03 | composer | 麦克风 / 截图 chip / 图片 tray / 图片质量 | `ChatView+Composer.swift:54-77,138-250,414-428`：mic 诚实占位「语音输入暂未接入」；截图 chip 与图片 tray 按能力位显示 | 同一 `ChatView` 代码；`AgentBackend.swift:62-63` 远程可写档支持图片 | D | 无（含共同的语音占位） | 语音接入后两端同步打开 `supportsVoiceInput` 能力位 | — |
| C-05 | composer | 斜杠命令 | `ChatView+SlashCommands.swift:11-31`、`ComposerAttachmentSheet.swift:20-22,109-161` 共享面板/卡片 | `RemoteConversationStore+ModelsPermissions.swift:256,271-273`：`slashCommands=[]`、`refreshSlashCommands` no-op | C | 远程 `/` 面板与附件 sheet 命令卡隐藏 | 远程 host 提供命令目录后再由 `slashCommands` 数据门控显示 | P2 |
| D-04 | 过程区 | 过程块 / 运行态 / 设置 | `ChatView+Timeline.swift:140-155,508-544`：`ActivityBlock` + `OfficialRunningStatusView`；`AppSettings.swift:475-492` 按 `activityDisplayBackend` 取 visibility/expansion | 同一 `ChatView+Timeline.swift`；`RemoteConversationStore+HistoryTimeline.swift:537` 返回 `.remote` | D | 无（渲染与设置共享） | 保持共享 | — |
| D-05 | 过程区 | 每轮收口 footer / 复制 | `MessageBubble.swift:63-94`：用量/时间 footer + 最终助手行复制 | 同一 `MessageBubble` | D | 无 | 保持共享（MessageBubble.swift:91-92 明确不做假反馈按钮） | — |
| A-14 | 过程区 | 更早历史加载模式 | `ConversationStoreProtocol.swift:83-84,160`：`usesExplicitOlderHistoryLoading=false`；`ChatView+Timeline.swift:173-178` 自动预取 + 16 行窗口 | `RemoteConversationStore+HistoryTimeline.swift:555` `true`；`ChatView+HistoryJump.swift:10-58` 下拉/按钮显式单页 50 条；`ChatView+Timeline.swift:87-123` 顶部触发 | A | 本机自动补历史、远程手动翻页，手势与视觉提示不同 | 统一为显式单页翻页（本机 DSH 已有 `session/follow` 分页能力则同步打开能力位），或抽象为同一 `historyLoadingStyle` 能力位 | P1 |
| A-15 | 过程区 | 历史行渲染与实时块 | `ConversationStoreProtocol.swift:94-97,159-162`：本机 `conversationRow(for:)=nil`、`showsLiveActivityBlock=true`、`activityGroup(for:)` 按 turn 挂 | `RemoteConversationStore+HistoryTimeline.swift:525-534,539-559`：富行 `ConversationRowView`、实时块仅非空组、`activityGroup(for:)=nil` | A | 同类消息气泡/过程组的组装位置与形态不同 | 收敛为同一 `officialTurnFlow` 驱动的渲染路径，差异只留数据源（本机事件流 vs 远程 turn-steps） | P1 |
| A-16 | 过程区 | 过程步骤加载 | `ConversationStoreProtocol.swift:98-105,163-168`：本机 `loadMoreActivitySteps`/`loadActivityStepDetail` 空实现、详情内联 | `ChatView+Timeline.swift:356-357,427-448` 调用远程分页/懒加载；`RemoteConversationStore+ActivityProcess.swift:47,112` | A | 远程过程卡有「加载更早步骤/详情」，本机无 | 数据能力位门控；若本机官方事件已内联则不显示假加载控件，文案对齐 | P2 |
| D-06 | 审批/提问 | 审批 Sheet | `ChatView.swift:210-216` 共享 `ApprovalSheet`；`ApprovalSheet.swift:170-186`「允许一次/拒绝」；`ChatStore+Lifecycle.swift:252-260` 收 `approval/request` | 同一 `ApprovalSheet`；`RemoteConversationStore+SSE.swift:482-508` 收 `approval/requested` | D | 无（弹层与按钮文案一致） | 保持共享 | — |
| A-17 | 审批/提问 | 审批提交字段/失败语义 | `ChatStore+Lifecycle.swift:273-280`：`respond(eventId:outcome:)`，成功后清卡 | `RemoteConversationStore+SSE.swift:566-602`、`AIHubDirectClient+Messaging.swift:214-241`：额外 `approvalId`、`POST approval/respond`，保留卡片显示 `approvalErrorText` | A | UI 一致，但失败重试/错卡文案与身份校验强度不同 | 统一 `ApprovalInfo` 身份字段与失败保留卡的协议语义 | P2 |
| C-06 | 审批/提问 | 提问卡（本机缺口） | `ConversationStoreProtocol.swift:149-156`：`pendingQuestion` 默认 nil、`respondQuestion` 空实现；`ChatStore+ProcessIngest.swift:114,181,215-217` 将 `ask_user_question` 仅记为过程；`HANDOFF.md:66` 明示未接 | `ChatView.swift:217-227` 共享 `QuestionSheet`；`RemoteConversationStore+SSE.swift:529-555` 收 `question/requested` 挂卡并作答 | C | 远程弹题卡可交互，本机只显示过程名称，无法作答 | 本机 DSH 补齐提问事件后复用共享 `QuestionSheet`（零 UI 改动）；未补齐前不造假按钮 | P0 |
| D-07 | 模型/权限/团队 | ModelPanelView + 团队开关 | `ChatDetailView.swift:125-129`、`ChatView.swift:205-209`、`ModelPanelView.swift:101-132`：`canManageTeam` 门控团队行 | `RemoteChatView.swift:156-160` 同面板；`RemoteConversationStore+ModelsPermissions.swift:236-247` 仅当 host 返回 `agentTeam` 才开 `canManageTeam` | D | 无（能力位门控一致；旧宿主诚实隐藏） | 保持共享 | — |
| A-18 | 模型/权限/团队 | 模型入口数量/位置 | `ChatDetailView.swift:283-285` header 菜单「选择模型」+ `ChatView+Composer.swift:367-412` composer 模型胶囊 + `SessionInfoSheet` | `RemoteChatView.swift:296-327` header 菜单无模型项；仅 composer 模型胶囊 + `SessionInfoSheet`（L422） | A | 本机 header 菜单能切模型、远程不能 | 统一菜单公共项「选择模型」，入口行为复用 `onOpenModelPanel` | P1 |
| A-19 | 模型/权限/团队 | 权限入口与显示名 | `ChatDetailView.swift:286-291,160-171` header 菜单「Agent 权限」+ `HMChatPermissionPanel`；`ChatStore.swift:161-163` 显示真实权限名 | `RemoteConversationStore+ModelsPermissions.swift:250-252` `permissionOptions=[]`、`currentPermissionDisplayName` 仅「可输入/只读」；入口仅 `SessionInfoSheet`（`RemoteChatView.swift:420-454`） | A | 权限入口与当前权限显示语义都不同 | 统一 header 权限胶囊/菜单项（复用 `HMChatPermissionPanel` 或统一跳 `SessionInfoSheet` 权限行）；远程 `/permission` 返回真实档位后同步 `permissionOptions` | P0 |
| A-20 | 模型/权限/团队 | 危险权限二次确认 | `ChatDetailView.swift:135-146`、`ChatView.swift:311-322`：「切换权限模式？」确认弹层 | `SessionInfoSheet.swift:179-193`：同文案弹层，只在信息卡内触发 | A | 同一确认流程入口位置不同 | 统一由 `setPermission` 门控层触发确认，入口位置随 A-19 统一 | P1 |
| A-21 | 模型/权限/团队 | 模型目录空态文案 | `ModelPanelView.swift:237-248`：`canSelectModel` 为真时「请到「设置 → 模型」添加供应商并获取模型。」 | 同文件 L242-244：`canSelectModel` 为假时「电脑端当前未返回可用模型，请确认电脑端模型配置后重试。」 | A | 空目录引导不同（可保留能力位分支，但口径需统一） | 统一空态模板 + 能力位副文案，保持不造假 | P2 |
| A-22 | 模型/权限/团队 | 模型切换门控文案 | `ChatDetailView.swift:409-416`：「当前引擎不支持切换模型 / 本机引擎尚未就绪，暂时无法切换模型」 | `RemoteChatView.swift:492-509`：`remoteModelBlockedReason` 区分 input 权限、目录 loading/ready/unavailable、未就绪；`RemoteConversationStore+ModelsPermissions.swift:279-299` 调 `selectModel` | A | 禁用原因展示粒度不同 | 统一 `modelBlockedReason` 生成逻辑，由连接/权限/目录状态组合而非后端名 | P1 |
| D-08 | 会话信息 | Sheet 骨架 | `SessionInfoSheet.swift:29-55,161-241,245-250`：hero + 六列 tiles + 权限行 + 详情卡 + 媒体卡 + 通知卡 | `RemoteChatView.swift:347,586-610` 注入同一 `HMSessionInfoSheet` | D | 无（共享 Sheet 与布局） | 保持共享 | — |
| A-23 | 会话信息 | pin/fork 门控与文案 | `ChatDetailView.swift:393,397-407,431-434,453-481`：按 `hasSessionID`/`supportsSessionFork`/`running` 判定 | `RemoteChatView.swift:546-578,613-662`：按 files.write/dispatch/在线/归档/写待决/运行态判定 | A | 同样的置顶/分叉按钮，禁用原因文案与条件不同 | 收敛为能力位 + 连接/归档/在途通用状态机，文案统一模板 | P1 |
| C-07 | 会话信息 | 删除/回收站 | `ChatDetailView.swift:418-419,439-440,488-502`、`SessionInfoSheet.swift:201-203,230-235`：确认弹层 +「移入回收站」 | `RemoteChatView.swift:603` `canTrash: false`；`SessionInfoSheet.swift:201` `if !model.isRemote && model.canTrash` 隐藏 | C | 本机可删、远程无入口 | 远程后端补 `/session/trash` 类端点后再打开 `supportsSessionDelete`；当前隐藏诚实 | P0 |
| A-24 | 会话信息 | 操作结果提示位置 | `ChatDetailView.swift:341-351,459,479`：pin/fork 结果走顶部 `infoNotice` 绿 toast | `RemoteChatView.swift:630,661`、`SessionInfoSheet.swift:169-171`：结果走 Sheet 内 `actionNotice` | A | 同样「已置顶」「已分叉并打开新会话」提示出现位置不同 | 统一 `HMSessionInfoActionOutcome` 消费：结果提示统一走顶部 `HMNotice`（或统一 Sheet 内），文案模板一致 | P1 |
| D-09 | 会话信息 | 通知偏好 / 轮次导航 | `SessionInfoSheet.swift:200,734-742`、`ChatDetailView.swift:130-134,310-313,517-536`：静音/始终提醒 + `TurnNavigationSheet` + 跳转失败 alert | `RemoteChatView.swift:161-165,348-351,439-447,687-705` 同组件，scope=`SessionLocalScope.remote(profileID:)` | D | 无（共享 UI，仅本地作用域不同） | 保持共享 | — |
| B-02 | 会话信息 | 工作台入口 | `ChatDetailView.swift:262-266,308-309`、`AgentBackend.swift:18,41`：`canOpenWorkbench` 门控 `WorkbenchView` | 无对应能力 | B | 仅本机有工作台 | 本机独有保留，按 A-04 收敛到统一「更多」菜单内 | P2 |
| A-25 | 会话信息 | 远程独有工具 | 无对应菜单项 | `RemoteChatView.swift:309-324`：「刷新到最新」「复制远程诊断」；`RemoteChatView.swift:95-98,185-187` 订阅 `remoteStatePublisher` | A | 远程多两个维护/诊断入口 | 不删能力，统一放到「更多」菜单，由 `capabilities`/连接态门控 | P2 |
| D-10 | 其它 | 错误 banner | `ChatView.swift:156-158`、`ChatView+EmptyState.swift:276-307` 共享 `errorBanner` | 同一 `ChatView`；`RemoteConversationStore+SendDraft.swift:96-118` 通过 `setActionError` 写 `errorText` | D | 无 | 保持共享 | — |
| C-08 | 其它 | 目标/待办条 | `ChatView.swift:159-167`：GoalBarView / TodoPanelView 由 `store.goal`/`store.todos` 门控 | `RemoteConversationStore+ModelsPermissions.swift:260-261`：`goal=nil`、`todos=[]` | C | 远程不显示目标/待办 | 远程 host 提供目标投影后由数据门控自动显示；当前诚实隐藏 | P2 |
| D-11 | 其它 | 统计条 | `ChatView.swift:191-198,342-354`：`SessionStatsBar` + 明细 sheet，按 `activityDisplayBackend` 取显示档位 | `RemoteConversationStore+ModelsPermissions.swift:224` 从 projections 解析 `sessionStats` | D | 无 | 保持共享 | — |
| D-12 | 其它 | 图片/媒体预览 | `ChatView.swift:323-328`：`ChatImagePreviewView` / 画廊；`SessionInfoSheet.swift:236-240` 注入 artifact loader/downloader | `RemoteChatView.swift:448-453,605` 提供真实远程 artifact 信息/下载 | D | 无（共享 UI + 远程下载器注入） | 保持共享 | — |
| A-26 | 其它 | 离线/未就绪文案 | `ChatDetailView.swift:412-413,505`：「本机引擎尚未就绪，暂时无法切换模型/权限」 | `RemoteChatView.swift:497-505,539-542,551-552`：「当前未连接电脑，无法查看或切换远程模型」「远程电脑当前离线或需重新配对…」 | A | 同一类不可用状态文案风格不同 | 统一连接态错误文案模板，由 `connectionStatus` + 能力位填充主语 | P2 |
| C-09 | 其它 | 语音输入 | `ChatView+Composer.swift:414-428`：mic 按钮诚实提示「语音输入暂未接入」 | 同一按钮与占位 | C | 双端共同缺口（诚实占位，无假按钮） | 纳入功能 backlog，接入时以能力位统一开启 | P2 |
| B-03 | 其它 | 本机供应商/回收站/引擎设置 | `AgentBackend.swift:33-51`、`HANDOFF.md:83`：供应商配置、本机回收站、本机默认权限等仅本机 | 远程无对应后端端点 | B | 仅本机可见的管理入口 | 保留本机独有；确保不出现在聊天页远程分支 | P2 |
| D-13 | 其它 | 协议与能力抽象 | `ConversationStoreProtocol.swift:12-147`、`AgentBackend.swift:9-65`、`ChatStore.swift:9`：统一只读状态/命令/能力位；`startNewSession` 返回 Bool 显式结果 | `RemoteConversationStore+ModelsPermissions.swift:375-379` 同协议实现 | D | 无 | 差异继续严格经 `AgentCapabilities`/权限门控表达，禁止按 `isRemote` 分叉 UI | — |

统计（共 51 条）：**A = 26，B = 3，C = 9，D = 13**。其中 P0 = 7（A-04、A-05、A-09、C-01、A-19、C-06、C-07）。

## 2. 统一布局建议（冻结稿候选）

原则：聊天页本体继续复用泛型 `ChatView<Store: ConversationStoreProtocol>`；`ChatDetailView`/`RemoteChatView` 仅做**导航壳 + store 构造 + 首屏/SSE 生命周期**，不再各写一套 header/menu/notice。所有差异由 `AgentCapabilities` + 连接态/权限态表示。

从上到下：

1. **Header（统一三列，安全区顶部 + 30 线与抽屉胶囊对齐）**
   - 左：`HMGlassChromeButton(systemName: "line.3.horizontal")` 打开抽屉；嵌套无抽屉时统一 `dismiss()` 回退（消除 A-01）。
   - 中：统一标题胶囊（含 `chevron.down` 与两行标题/状态；点击打开 `HMSessionInfoSheet`）。状态行统一规则：生成中优先「等待你的批准/等待你的回答」，否则「正在生成」；空闲「模式 · 模型」，缺省统一文案（消除 A-02/A-03）。
   - 右：统一 `ellipsis`「更多」菜单（消除 A-04/A-06/A-07）。公共菜单项：选择模型、Agent 权限、轮次导航；本机 `canOpenWorkbench` 增加「工作台」；远程连接可用时增加「刷新到最新」「复制远程诊断」（消除 A-05/A-18/A-25）。本机 `HMChatModePanel`/`HMChatPermissionPanel` 锚定浮层与远程统一入口。
2. **顶部瞬时通知（单一 `HMNotice` 通道）**
   - 合并 `infoNotice`、`composerPlaceholderNotice` 与 `HMSessionInfoActionOutcome` 的提示：同一个位置/样式/时长，tone 由成功/信息/失败决定（消除 A-08/A-13/A-24）。
3. **内容区（messagesArea，共享 `ChatView+Timeline`）**
   - 空态：统一空态容器与版式。`supportsLocalWorkspaceSetup` 为真时显示欢迎创作页（工作区胶囊、模式分段、建议任务）；为假且 `canSend` 为真时显示同版式的「可写空态」引导；只读档显示「只读历史 · 来自电脑端会话」诚实空态（消除 A-09/A-10，收敛 C-01/C-02/C-04/B-01）。远程创建会话端点就绪后，空态增加统一「新建会话」入口。
   - 时间线：统一 `officialTurnFlow` 驱动的 `ActivityBlock` + `ConversationRowView` + `MessageBubble`，历史翻页统一为显式单页（由 `usesExplicitOlderHistoryLoading` 能力位决定，目标两端一致）；每轮收口 footer/复制、压缩 marker、终端行、运行态 `OfficialRunningStatusView` 双端一致（收敛 A-14/A-15/A-16）。
4. **过程/运行态与底部辅助条**
   - 过程开关/折叠设置按 `activityDisplayBackend` 读取同一 `AppSettings` 接口（D-04）；`errorBanner`、Goal/Todo、命令反馈、忙发送队列条均共享，由数据/能力位门控（D-10、C-03、C-08）。
5. **Composer（共享 `ChatView.composer`）**
   - 统一玻璃容器、`HMComposerMorphLayout`、`+` / modelChip / mic / 发送停止按钮；`canSend` 决定可写态或只读诚实底栏；`supportsComposerAttachments`/`supportsFileAttachments`/`supportsLocalFileUpload`/`supportsBusySend` 决定附件、占位文案、上传说明与生成中按钮（收敛 A-10/A-11/A-12/C-03/C-05/D-03）。
   - mic 与语音保持诚实占位直到能力接入（C-09）。
6. **SessionStatsBar（composer 正下方，键盘可见时隐藏）**：共享，按 `activityDisplayBackend` 取档位（D-11）。
7. **Sheet / Panels（共享组件，能力位门控）**
   - `SessionInfoSheet`：六列 tiles（模型、置顶、分叉、通知、媒体、删除）；删除行仅 `!isRemote && canTrash`（C-07）；pin/fork 门控与文案统一（A-23）；结果提示统一走顶部 HMNotice（A-24）。
   - `ModelPanelView`（含团队开关 `canManageTeam`）、`ApprovalSheet`、`QuestionSheet`、`TurnNavigationSheet`、`ComposerAttachmentSheet`、`WorkbenchView`（本机 `canOpenWorkbench`）、权限二次确认弹层（统一触发点，A-20）。

**开放问题（需产品/后端拍板，附推荐）**
1. 远程「新建会话」语义：推荐先与当前首屏口径一致（无记录落本地草稿页）；若产品要求远程真新建，需后端补 `session/create` 等价端点后再开放 `supportsRemoteNewSession`，期间不放假按钮。
2. Header 右侧形态：推荐统一为「更多」菜单，把本机工作台移入菜单按 `canOpenWorkbench` 显示，消除右侧图标分叉（A-04）。
3. 权限显示口径：推荐远程 `/permission` 返回真实档位以统一 `permissionOptions`；在后端补齐前，统一 header 权限胶囊点击进 `SessionInfoSheet` 权限行，文案统一（A-19）。
4. 本机提问卡：推荐本机 DSH 补齐 `question/requested` 等价事件后直接复用共享 `QuestionSheet`；未补齐前不造假按钮（C-06）。
5. 顶部提示通道：推荐统一为顶部 `HMNotice`（含 SessionInfoSheet 动作结果），替换现有三套提示位置（A-08/A-24）。
6. 历史翻页：推荐统一为显式单页 50 条（远端现行方案），本机若能在 `session/follow` 上提供同语义游标则对齐（A-14）。

## 3. 不能统一/需要后端补齐的项（C / B）

**C 类（能力缺失 → 隐藏或诚实占位，需后端/插件补齐）**
- C-01 远程新建会话端点：当前 `startNewSession` no-op（`RemoteConversationStore+ModelsPermissions.swift:375-379`）；补齐前无入口，补后统一空态「新建会话」。
- C-02 远程 presets/模式目录：`agentPresets=[]`、`switchPreset` no-op（`RemoteConversationStore+ModelsPermissions.swift:253-255,267-277`）；host 返回 presets 后统一欢迎页模式分段。
- C-03 生成中排队/插话：远程 `supportsBusySend=false`（`AgentBackend.swift:57-64`、`RemoteConversationStore+SendDraft.swift:108-111`）；需远程插件队列/插话协议。
- C-04 远程只读档底栏：由 `AgentCapabilities.aiHubReadOnly` 诚实占位，非缺陷；如需只读档也输入则需后端开放写权限。
- C-05 远程斜杠命令目录：`slashCommands=[]`、`refreshSlashCommands` no-op（`RemoteConversationStore+ModelsPermissions.swift:256,271-273`）；需 `/commands/list` 等价端点。
- C-06 本机提问卡：`pendingQuestion` 默认 nil（`ConversationStoreProtocol.swift:149-156`），本机 `ask_user_question` 仅过程展示（`ChatStore+ProcessIngest.swift:114,181,215-217`、`HANDOFF.md:66`）；需本机 DSH 下发提问事件后复用 `QuestionSheet`。
- C-07 远程删除/回收站：`canTrash: false`（`RemoteChatView.swift:603`、`SessionInfoSheet.swift:201`）；需远程会话删除端点。
- C-08 远程目标/待办：`goal=nil`、`todos=[]`（`RemoteConversationStore+ModelsPermissions.swift:260-261`）；需 projections 暴露目标/待办。
- C-09 语音输入：双端均诚实占位（`ChatView+Composer.swift:414-428`）；需语音识别/转写后端与能力位。

**B 类（本机独有合理保留，不要求远程补齐）**
- B-01 欢迎页工作区选择/新建：本机 App 沙盒目录专属（`ChatView+EmptyState.swift:13,185-253`，`supportsLocalWorkspaceSetup`）。
- B-02 工作台入口与 `WorkbenchView`：本机 DSH 文件/工作台专属（`ChatDetailView.swift:262-266,308-309`，`canOpenWorkbench`）。
- B-03 供应商配置、本机回收站、本机默认权限等本机设置：依赖本机引擎与本地存储（`AgentBackend.swift:33-51`、`HANDOFF.md:83`）。
