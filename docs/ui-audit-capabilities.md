# UI 统一审计 C：本机 / 远程能力与端点矩阵

> 历史审计稿（build 107 基线）：行号/文件名可能已随后续拆分/删除漂移；当前事实以 `docs/ui-unification-audit.md` v1.13 与 `docs/source-map.md` 为准。


- 审计人：backend-ios-2（只读源码审计，未改任何 Swift / JS / 配置）
- 日期：2026-12-30
- 基线：build 107（`62c65bb`）
- 远程插件核对对象：`dsh-mobile-plugin@0.5.233`，实际安装路径 `C:\Users\Administrator\.dsh\profiles\desktop\node_modules\dsh-mobile-plugin`（`package.json` 版本字段为 `0.5.233`；路由表在 `lib/routes/mobile-api.js`，权限表在 `lib/mobile/permissions.js`）。注意：`docs/aihub-direct-architecture.md` 的设计稿仍写 `0.5.222`，本文以**已安装的 0.5.233 源码**为准。
- 方法：逐文件阅读本机 `HarnessMobile/WebEngine.swift`、`ChatStore*.swift`、`ConversationStoreProtocol.swift`；远程 `AIHubDirectClient*.swift`、`RemoteConnectionState*.swift`、`RemoteConversationStore*.swift`、`AIHubSessionStream.swift`、`RemoteHistoryStore.swift`、`RemoteChatView.swift`、`RemoteConnectionDetailView.swift`、`Root/HMRootRemoteWorkspaceList.swift` 等；对照插件 `lib/routes/mobile-api.js`、`lib/mobile/*.js`。均为静态源码事实，未做真机运行验证。

## 分类口径

- **A**：本机与远程都有（含远程后端已有、App 远程已接）→ UI 应统一，用同一组件/同一条命令面。
- **B**：本机独有且合理（远程没有对应语义，不作为缺口）。
- **C**：远程缺（插件无端点，App 调用层也没有）→ 必须隐藏 / 诚实占位 / 进 backend backlog。
- **D**：远程后端（插件）已有端点或协议，但 App 远程调用层 / UI 未接。
- **E**：两端都无。
- **R**：远程独有且 App 远程已接（A/B/C/D/E 之外的镜像情形，单列计数，不计入 A–E）。

> 说明：本机 App 的 `ConversationStore` 走官方 DSH `/api/<method>` + `/api/remote.mux`；远程 App 的 `RemoteConversationStore` 走插件 `/api/mobile/v1/*`（`AIHubDirectClient`），两者不是同一协议，但共享 `ChatView` / `ConversationStoreProtocol` / `AgentCapabilities`。本机 `ChatTransport` 只有本机实现 `WebEngineClient`（`WebEngine.swift:73`），远程不使用 `ChatTransport`。

---

## 1. 能力矩阵

> 证据格式 `文件:行`；插件文件均位于 `C:\Users\Administrator\.dsh\profiles\desktop\node_modules\dsh-mobile-plugin\` 下，简写为 `plugin:<相对路径>:行`。

### 1.1 会话管理

| # | 功能 | 本机支持（证据） | 远程支持（证据） | 分类 | 备注 |
|---:|---|---|---|---|---|
| 1 | 会话列表 | 是：`ChatStore+Sessions.swift:221-247`（`session/list`；`ChatStore+Lifecycle.swift:188-200` `workspace/follow` 增量） | 是：`AIHubDirectClient+Read.swift:8-13`（`GET sessions`）；`RemoteConnectionState.swift:445-493`；`Root/HMRootRemoteWorkspaceList.swift:81-115` | A | 本机实时 `workspace/follow`，远程靠 `GET /sessions` 刷新 |
| 2 | 加载历史 / 分页 | 是：`ChatStore+Lifecycle.swift:285-307`（`session/follow`）；`ChatStore+History.swift:127-206`（`session/page`，L164） | 是：`RemoteHistoryStore.swift:280-322`（`session/messages` + `beforeSeq`）；`:391-399` 刷新；`RemoteConversationStore+SSE.swift:9-56`（`session/stream`） | A | 远程历史首个快照 50/200 条并由 SSE 增量合并 |
| 3 | 新建会话 | 是：`ChatStore+Sessions.swift:90-151`（`session/create`，L146）；`:251-294` | 是：`AIHubDirectClient+Write.swift:30-39`（`session/new`）；`RemoteConnectionState+WriteActions.swift:549-570`；`Root/HMRootRemoteWorkspaceList.swift:572` | A | 本机可复用 blank；远程 `session/new` 仅传 `workspaceId` |
| 4 | 切换 / 打开会话 | 是：`ChatStore+Sessions.swift:298-326` | 是：`Root/HMRootRemoteWorkspaceList.swift:47,592-630`；`ContentView.swift:257`；`RemoteChatView.swift:61-92` | A | 远程每次按 profile+session 新建 `RemoteConversationStore` |
| 5 | 发送消息 | 是：`ChatStore+DraftSend.swift:142-181`（`session/prompt`，L169） | 是：`AIHubDirectClient+Messaging.swift:157-205`（`session/send`）；`RemoteConversationStore+SendDraft.swift:198-250` | A | 均用 clientMessageId/requestId 幂等 |
| 6 | 停止生成 | 是：`ChatStore+DraftSend.swift:96-105`（`session/cancel`） | 是：`AIHubDirectClient+Messaging.swift:208-212`（`session/stop`）；`RemoteConversationStore+SendDraft.swift:573-612`（L598） | A | — |
| 7 | 继续失败的回合 | 否：发送入口要求非空文本或图片（`ChatStore+DraftSend.swift:145`；`AIHubDirectClient+Messaging.swift:168-171` 对应远程） | 后端有：`plugin:lib/mobile/send-continuation.js:15-29`、`plugin:lib/mobile/session-send.js:145-149,247-260`；App 未接：Swift 无 `continuation` / `mobile-continue-` 参数 | D | 远程 `session/send` 支持空 content + `continuation:true` → host 按 retry；App 无入口；本机 host 能力未验证（App 无入口） |
| 8 | 分叉会话 | 是：`ChatStore+Sessions.swift:345-358`（`session/fork`）；`ChatDetailView.swift:397,469` | 是：`AIHubDirectClient+Write.swift:21-28`；`RemoteConnectionState+WriteActions.swift:319-359`；`Root/HMRootRemoteWorkspaceList.swift:656`；`RemoteChatView.swift:637-662` | A | 远程分叉受 `dispatch` 权限门控 |
| 9 | 重命名会话 | 是：`ChatStore+Sessions.swift:330-343`（`session/rename`）；`LocalSidebarPage.swift:531-537` | 是：`AIHubDirectClient+Write.swift:8-17`；`RemoteConnectionState+WriteActions.swift:286-317`；`Root/HMRootRemoteWorkspaceList.swift:651` | A | — |
| 10 | 归档会话 | 是：`ChatStore+Sessions.swift:360-382`（`workspace/archiveSession`）；`LocalSidebarPage.swift:621-624` | 是：`AIHubDirectClient+Write.swift:111-120`（`workspace/archive-session`）；`RemoteConnectionState+WriteActions.swift:392-424`；`Root/HMRootRemoteWorkspaceList.swift:673` | A | 远程运行中需 `stopActivity` 二次确认（`HMRootRemoteWorkspaceList.swift:745,763-773`） |
| 11 | 取消归档 | 是：`ChatStore+TrashArchive.swift:176-209`（session-delete `apply unarchive`）；`LocalSidebarPage.swift:705-709` | 是：`AIHubDirectClient+Read.swift:53-60`（`workspace/unarchive-session`）；`RemoteConnectionState+WriteActions.swift:426-450`；`RemoteConnectionDetailView.swift:364`；`Root/HMRootRemoteWorkspaceList.swift:678` | A | 本机依赖 App 内嵌 `@xrn1997/dsh-session-delete` 插件；远程是插件一等路由 |
| 12 | 置顶 / 取消置顶会话 | 是：`ChatStore+Workspaces.swift:9-15`（`workspace/pinSession` / `unpinSession`）；`LocalSidebarPage.swift:672-674` | 是：`AIHubDirectClient+Write.swift:91-107`（`workspace/pin-session` / `unpin-session`）；`RemoteConnectionState+WriteActions.swift:361-390`；`Root/HMRootRemoteWorkspaceList.swift:648`；`RemoteChatView.swift:613-634` | A | 远程受 `files.write` 门控 |
| 13 | 删除会话（移入回收站） | 是：`ChatStore+SessionDelete.swift:182-259`（`POST /api/dsh-session-delete-api/apply action=delete`）；`LocalSidebarPage.swift:771` | 否：插件路由表无 session delete/trash/purge 端点（`plugin:lib/routes/mobile-api.js` 全表）；App `RemoteChatView.swift:603` `canTrash:false`，`SessionInfoSheet.swift:201` 对远程不显示回收站入口 | C | **C1：缺插件端点**；App 远程调用层也没有对应 client 方法；本机依赖 bundled `@xrn1997/dsh-session-delete` |
| 14 | 回收站列表 / 恢复 | 是：`ChatStore+TrashArchive.swift:61-85`（GET list）、`:136-172`（apply restore）；`SessionManagementView.swift:516,545` | 否：插件无 `/trash`、`/trash/restore` 或等效端点；远程 UI 无回收站入口 | C | **C2：缺插件端点**（同 C1） |
| 15 | 彻底删除（purge，二次确认） | 是：`ChatStore+SessionDelete.swift:262-312`（apply purge）；`SessionManagementView.swift:566`；`SessionDeleteConfirmSheet.swift:4,132` | 否：插件无 purge 端点；`RemoteChatView.swift:603` | C | **C3：缺插件端点**（同 C1） |
| 16 | 搜索会话 | 是：`ChatStore+Workspaces.swift:17-23`（`session/search`）；`Root/HMRootHeader.swift:255`；`SessionDrawer/HMDrawerOverlay.swift:336` | 后端有：`plugin:lib/routes/mobile-api.js:1317`（`session/search`）；App 远程仅本地过滤：`RemoteConnectionDetailView.swift:40-52,279` 注释明确「不调用任何远端搜索接口」 | D | 远程列表搜索只匹配已加载标题/预览/工作区/标签，不能搜历史正文 |
| 17 | 按工作区归属 / 分组 | 是：`ChatStore+Sessions.swift:48-53`；`ChatStore+Lifecycle.swift:225-229`（baseline `items[].sessionIds`） | 是：`RemoteConnectionState.swift:491-493`；`RemoteConnectionModels.swift:208-278`（`workspaces` 的 `sessionIds` 分组，未归属进 `__ungrouped__`） | A | — |

### 1.2 会话运行态

| # | 功能 | 本机支持（证据） | 远程支持（证据） | 分类 | 备注 |
|---:|---|---|---|---|---|
| 18 | running 状态 / 等待交互 | 是：`ChatStore+Sessions.swift:234-238`（`running`）；`ChatStore.swift:19,67`（`isSending`）；`ChatDetailView.swift:384-385` | 是：`RemoteConnectionModels.swift:141-150,190`（`running` / `pendingInteraction`）；`RemoteChatView.swift:516-522`；`Root/HMRootRemoteWorkspaceList.swift:592-606` | A | 远程额外有 `pendingInteraction`（approval/plan-review/question） |
| 19 | 审批卡（approval） | 是：`ChatStore+Lifecycle.swift:252-263`（`$events` waterfall `approval/request`）、`:266-282`（`$events/result`）；`ChatView.swift` 共享 `ApprovalSheet` | 是：`RemoteConversationStore+SSE.swift:482-525`（`approval/requested、resolved`）、`:566-612`（`respondApproval`）；`AIHubDirectClient+Messaging.swift:217-242`；`plugin:lib/routes/mobile-api.js:1358` | A | 远程审批需 `approve` 权限位 |
| 20 | 提问卡（question / ask-user） | 否：`ConversationStoreProtocol.swift:149-156` 本机默认 `pendingQuestion=nil`、`respondQuestion` 空实现；`ChatStore+Lifecycle.swift:252-263` 只处理 `approval/request`，其它事件回 `next`（L261-262）；本机 DSH ask-user 事件是否会被此分支丢弃待真机核对 | 是：`RemoteConversationStore+SSE.swift:529-553`（`question/requested、resolved`）、`:627-676`（`respondQuestion`）；`AIHubDirectClient+Messaging.swift:247-257`；`plugin:lib/routes/mobile-api.js:1357`；共享 `QuestionSheet`（`ChatView.swift:125-127,218-223`） | R | 远程独有且已接；本机 App 未接提问事件 |
| 21 | 排队 / 插话（queue / steer） | 是：`ChatStore+DraftSend.swift:146-147`（生成中走 `sendWhileBusy`）、`:185-224`（`session/prompt` 带 `mode=queue/steer`）；`ChatView+Composer.swift:576-602` | 后端有：`AIHubDirectClient+Messaging.swift:173-175,203`（client 支持 `mode`）；`plugin:lib/mobile/session-send.js` mode 分支；`plugin:lib/routes/mobile-api.js:1362`（`session/queue/update`）。App 阻断：`RemoteConversationStore+SendDraft.swift:108-111`（`supportsBusySend=false` 直接报错）、`:219`（`mode: nil`）；`AgentBackend.swift:57-64` `aiHubWritable` 未开 `supportsBusySend` | D | 远程后端已支持，App 能力位与调用层都没放开 |
| 22 | 子代理目录 / 续话 / 打断 | 否：本机 App 只在工具卡里显示 subagent 调用（`ConversationActivitySupport.swift:339,366`；`OfficialProcessPresentation.swift:84`），无子代理列表/续话入口 | 后端有：`plugin:lib/routes/mobile-api.js:1257`（`session/children`）、`:1534`（`subagents`）、`:1538-1539`（`subagents/prompt、interrupt`）；App 远程无任何 Swift 调用 | D | 远程团队看板/子代理续话可直接用插件端点 |
| 23 | 智能体团队开关 | 是：`ChatStore+Workspaces.swift:26-33`（`agentTeams/setEnabled`）；`ModelPanelView.swift:98-118` | 是：`RemoteConversationStore+ModelsPermissions.swift:236-247`（从 `/session/stats` 的 `projections.agentTeam` 开 `canManageTeam` 并读 `enabled`）、`:322-358`（`session/team-mode`）；`AIHubDirectClient+Write.swift:82-88`；`plugin:lib/routes/mobile-api.js:1310`；`plugin:lib/mobile/session-team.js:63-74` | A | 远程仅在 host 返回 `agentTeam` 投影时显示开关（旧宿主诚实隐藏） |
| 24 | 目标 goal（查看 / 暂停 / 恢复 / 编辑 / 清除） | 是：`ChatStore+StatsPermission.swift:108-117`（解析 `projections.goal`）、`:126-133`；`:364-412`（`goals/pause、resume、edit、clear`）；`GoalBarView.swift`；`CommandPaletteView.swift:490` | 后端有：`plugin:lib/mobile/session-stats.js:27-53`（`/session/stats` 返回整包 projections，含 goal）、`plugin:lib/mobile/session-goal.js:18-44`、`plugin:lib/routes/mobile-api.js:1361`（`session/goal`）。App 未接：`RemoteConversationStore+ModelsPermissions.swift:250-261`（`goal` 恒 nil）、`:385-399`（pause/resume/edit/clear 直接 throw） | D | 远程 App 连 goal 展示都没解析 |
| 25 | 待办 todo | 是：`ChatStore+StatsPermission.swift:85-93,130`（解析 `projections.todos`）；`TodoPanelView.swift` | 后端有：`plugin:lib/mobile/session-stats.js:42-53`（projections 原样含 todos）；App 未接：`RemoteConversationStore+ModelsPermissions.swift:261`（`todos` 恒 `[]`） | D | 远程无 TodoPanel 数据 |
| 26 | 用量 / 统计（token、速度、上下文压力） | 是：`ChatStore+StatsPermission.swift:23-83`（解析 `sessionStats/tokenUsage/contextPressure/contextBreakdown`）、`:126-133`；`SessionStatsBar.swift`、`StatsOverlayView.swift` | 是：`AIHubDirectClient+Read.swift:39-50`（`session/stats`）；`RemoteConversationStore+ModelsPermissions.swift:199-234`（同一 `parseSessionStats`）；共享 `SessionStatsBar` | A | 同一解析口径 `ConversationStore.parseSessionStats` |
| 27 | 上下文压缩 / compact | 是：官方斜杠命令目录 `ChatStore+StatsPermission.swift:293-314`（`commands/list`）→ `:318-362`（`commands/execute`）；`ChatView+SlashCommands.swift` | 后端有：`plugin:lib/mobile/session-send.js:87-99,180-215`（`/compact` 等经 `commands.execute` 派发）；但 App 远程无命令目录/菜单（见 #37），只能手输 `/compact` | A | 远端宿主能力在；入口不一致（菜单缺失计入 #37 D） |
| 28 | 导出 / 分享会话记录 | 否：`SessionInfoSheet.swift:405-416` 明确「分享暂未接入」；`LocalSidebarPage.swift:642,695` 的 export 是运行日志不是会话记录 | 后端有：`plugin:lib/routes/mobile-api.js:1451`（`session-log`）、`:1286`（`session/archive` zip）；App 未接：Swift 无 `session-log` 调用，`SessionInfoSheet.swift:407` 占位 | D | App 两端都没有会话导出 UI；远程插件已有可代取导出的端点 |
| 29 | 已读 / 未读 | 否：本机 App 无已读上报/未读徽标代码 | 后端有：`plugin:lib/read-receipt.cjs:183-224`（`recordRead`/`readAtOf` 落盘水位）、`plugin:lib/routes/mobile-api.js:1300`（`session/read`）；App 未接：Swift 无 `session/read` 调用，无 unread 字段消费 | D | 远程后端只提供了水位写入口与台账，App 未接 |
| 30 | APNs / 后台推送 | 否：`SettingsNotificationsPage.swift:188-198` 明示「当前仅支持本地通知」「锁屏/后台稳定推送（APNs）尚未接入」；无远程推送注册代码 | 后端部分有：`plugin:lib/mobile/push-notify.js:11-45`（host 侧经总控调 APNs，完成/失败/待处理推送、outbox）；App 无 APNs 注册与 device token 上报 | D | 远程 host 推送链在，iOS 端未接；本机无 |
| 31 | 标题生成 / 同步 | 是：`ChatStore+Events.swift:215-220`（`session/title` 事件更新 `sessions` / `currentTitle`） | 部分：标题由电脑端 DSH 生成，App 经 `GET /session`（`RemoteHistoryStore.swift:594-599`）和 `GET /sessions`（`AIHubDirectClient+Read.swift:8-13`）拿到；`RemoteConversationStore+SSE.swift:175-545` 未处理 `session/title` 事件，只能等列表/详情刷新 | A | 两端都有自动标题；远程无实时标题事件，属刷新延迟差异 |

### 1.3 输入

| # | 功能 | 本机支持（证据） | 远程支持（证据） | 分类 | 备注 |
|---:|---|---|---|---|---|
| 32 | 文本输入 / 发送 | 是：`ChatStore+DraftSend.swift:127-181`；`ChatView+Composer.swift` | 是：`AIHubDirectClient+Messaging.swift:157-205`；`RemoteConversationStore+SendDraft.swift:94-250` | A | 共享 composer |
| 33 | 图片（内联 / 分片上传） | 是：`ChatStore+DraftSend.swift:127-139`（图片 base64 内联进 `session/prompt` content）；`ChatView+Composer.swift:321-361` | 是：`RemoteConversationStore+SendDraft.swift:252-271`（≤1.5MB 内联，超出逐张分片上传）；`AIHubDirectClient+Messaging.swift:13-102`（`upload/begin→chunk→finish`，失败 abort）；`plugin:lib/routes/mobile-api.js:1729-1732` | A | 本机内联无分片；远程两种都支持 |
| 34 | 非图片文件上传 | 是：`ChatView+Composer.swift:713-753`（复制到工作区 `uploads/`）、`:866-881`（正文附带相对路径）；`ComposerAttachmentSheet.swift:83-88` | 是：`AIHubDirectClient+Messaging.swift:25-42`（`uploadInboxFile`）；`RemoteConversationStore+SendDraft.swift:275-318`（上传电脑端会话收件箱并写 `@绝对路径`）；`plugin:lib/routes/mobile-api.js:1729-1732` | A | 语义不同：本机复制进沙盒工作区，远程上传电脑收件箱（均以 @路径 提示宿主） |
| 35 | @路径补全 / 引用发现 | 否：本机 App 无 @ 自动补全 UI/调用（只在发送文本里附带相对路径） | 后端有：`plugin:lib/routes/mobile-api.js:1544-1545`（`file-references`、`session-references`；`plugin:lib/mobile/references.js`）；App 未接：Swift 无对应调用 | D | 远程后端已支持文件/会话引用候选 |
| 36 | 草稿（按会话保留） | 是：`ChatStore+DraftSend.swift:11-75`；`ChatModels.swift:361-378` | 是：`RemoteConversationStore+SendDraft.swift:11-70`；`RemoteChatDraftStore.swift:12-89`（App 根级内存草稿，按 profile+session 保留） | A | 两端均为进程内内存，不落盘 |
| 37 | 斜杠命令菜单 / 执行 | 是：`ChatStore+StatsPermission.swift:293-314`（`commands/list`）、`:318-362`（`commands/execute`）；`ChatView+SlashCommands.swift:30` 面板筛选 | 后端有：`plugin:lib/routes/mobile-api.js:1299`（`commands` 目录）、`plugin:lib/mobile/command-catalog.js`、`plugin:lib/mobile/session-send.js:87-99,180-215`（手输 `/xxx` 派发 `commands.execute`）；App 未接：`RemoteConversationStore+ModelsPermissions.swift:253-256`（`slashCommands` 恒空）、`:271-273`（`refreshSlashCommands` 空实现） | D | 远程手输斜杠命令仍可被插件执行；缺目录与补全面板 |
| 38 | 语音输入 / 朗读 TTS | 否：`ChatView+Composer.swift:417-427` 明确「语音输入暂未接入」；无录音/TTS 代码 | 后端有：`plugin:lib/routes/mobile-api.js:1779-1798`（`voice/capabilities、transcribe、speak-capabilities、speak、note、lexicon/learn、stream`）；`plugin:lib/mobile/voice/routes.js:104-304`；权限见 `plugin:lib/mobile/permissions.js:369-382`；App 未接：Swift 无 voice 调用 | D | 远程插件语音输入+朗读能力齐全，App 仅占位 |

### 1.4 模型 / 配置

| # | 功能 | 本机支持（证据） | 远程支持（证据） | 分类 | 备注 |
|---:|---|---|---|---|---|
| 39 | 模型目录 / 切换 / 推理档 | 是：`ChatStore+Lifecycle.swift:74-76,107-150`（`models/catalog`）；`ChatStore+DraftSend.swift:107-125`（`session/selectModel`）；`ModelPanelView.swift`、`EffortStardustSlider.swift` | 是：`AIHubDirectClient+Write.swift:43-77`（`session/models`、`session/select-model`）；`RemoteConversationStore+ModelsPermissions.swift:98-189,280-320`；共享 `ModelPanelView` | A | 远程只改当前会话模型，不改电脑默认；受 `input` 权限门控 |
| 40 | 供应商配置（增删改 / 发现模型 / 渠道 / 模型能力） | 是：`ChatStore+Providers.swift:70-88,146-172,200-360,363-425`（`settings/describe、update`、`llm/discoverModels`、`credentials/set、unset`）；`ProvidersView.swift:5,45`、`ProviderEditorView.swift`、`ModelConfigView.swift` | 后端有：`plugin:lib/routes/mobile-api.js:1461-1476`（`llm/providers、models`、`channels*`、`model-meta*`）、`:1456-1460`（`host-settings`）；`plugin:lib/mobile/host-settings.js:365-437`、`channels.js`；App 未接：Swift 无这些路径调用（`settings/describe` 仅本机 `ChatStore+Providers.swift:71`） | D | App 的「设置/供应商」入口绑定本机 `ConversationStore`（`HMRootUtility.swift:34-42`、`ContentView.swift:253`） |
| 41 | 官方 DeepSeek Key | 是：`ChatStore+Providers.swift:42-63`（`credentials/set`）；`OfficialDeepSeekEditorView.swift:5`；`ProvidersView.swift:45` | 后端有：`plugin:lib/routes/mobile-api.js:1458`（`deepseek-account`）、`:1479-1481`（`credentials` describe/set/unset）；App 远程未接 | D | 远程插件支持读账号/写凭据，App 无远程设置入口 |
| 42 | 会话权限预设 / 切换 | 是：`ChatStore+StatsPermission.swift:155-203`（`permissionPresets/catalog`、`permissionPresets/set`）；`PermissionPickerView.swift`；共享 `SessionInfoSheet` 权限区 | 是（命令桥接）：`RemotePermissionSupport.swift:9-68`（发送 `/permission` 与 `/permission <value>` 到 `session/send`，轮询 `session/messages` 解析 `current preset ...` / `preset <name>`）；`RemoteConversationStore+ModelsPermissions.swift:12-95`；`RemoteChatView.swift:423-435,458-474`；权限位 `plugin:lib/mobile/permissions.js:33,313-321`（`session/send` 归 `input`） | A | 远程无专用 permission 路由，靠宿主斜杠命令桥接；SSE `permission/preset` 更新值（`RemotePermissionSupport.swift:70-78`） |
| 43 | 默认权限预设（新会话） | 是：`ChatStore+StatsPermission.swift:205-211`（`settings/update ns=permission`） | 后端有：`plugin:lib/mobile/host-settings.js:283-318`（给 `permission` 命名空间补 `presets` 目录）、`:490-518`（`host-settings/mutate`）；`plugin:lib/routes/mobile-api.js:1460`；App 远程未接 | D | 远程 App 无宿主设置页，不调用 `host-settings*` |
| 44 | Agent preset 切换 / 管理 | 是：`ChatStore+StatsPermission.swift:270-290`（`agentPresets/list`）；`ChatStore+Workspaces.swift:116-120`（空会话切换后重建 blank，`session/create` 带 `agentPreset`）；`ModelPanelView.swift` 模式芯片 | 后端有：`plugin:lib/routes/mobile-api.js:1320,1324-1329`（`agent-presets` list/read/copy/remove/default）；`plugin:lib/mobile/session-new.js:148-151`（`session/new` 接受 `agentPreset`）。App 未接：`RemoteConversationStore+ModelsPermissions.swift:253-255`（`agentPresets=[]`）、`:267-277`（`refreshAgentPresets`/`switchPreset` 空实现）；`AIHubDirectClient+Write.swift:30-39` 只传 `workspaceId` | D | 远程后端只支持列表/管理/新建时定档；App 没有透传 |
| 45 | 联网搜索（web-search-free） | 是：`ChatStore+WebSearch.swift:88,98,136,147-245`（`settings/describe、mutate`、`/api/web-search-free/test-keys`）；`ExtensionsView.swift:24-25` → `WebSearchSettingsView`（`ExtensionsView.swift:3-4` 注释写明仅本机 Agent） | 后端部分有：`plugin:lib/mobile/host-settings.js:240-256`（处理 `web`/`web-deepseek-api`/`web-search-deepseek` 命名空间）、`:321-357`（`host-settings` 返回所有命名空间 + `webProviders`）、`:490-518`（通用 `mutate`）；`plugin:lib/routes/mobile-api.js:1456,1460`；App 远程未接（无远程设置调用） | D | 远程 App 扩展页/设置页只操作本机 `ConversationStore`（`HMRootUtility.swift:34-42`）；远程配置需先由插件 host-settings 暴露对应命名空间（电脑端需装有该插件） |

### 1.5 工作区

| # | 功能 | 本机支持（证据） | 远程支持（证据） | 分类 | 备注 |
|---:|---|---|---|---|---|
| 46 | 工作区列表 | 是：`ChatStore+Lifecycle.swift:188-200,225-229`（`workspace/follow`）；`LocalSidebarPage.swift` | 是：`AIHubDirectClient+Read.swift:15-20`（`GET workspaces`）；`RemoteConnectionState.swift:450-493`；`RemoteConnectionModels.swift:208-278` | A | 远程还容忍 workspaces 失败降级为未分组（`RemoteConnectionState.swift:461-517`） |
| 47 | 创建工作区 | 是：`ChatStore+Workspaces.swift:36-58`（沙盒建目录 + `workspace/create` + `workspace/rename`）；`AddWorkspaceView.swift:3,54` | 是：`AIHubDirectClient+Directory.swift:39-49`（`workspace/create`）；`RemoteConnectionState+Directory.swift:123-170`（创建 + rename）；`RemoteAddWorkspaceSheet.swift`；`plugin:lib/routes/mobile-api.js:1373` | A | 远程先浏览/建远程目录再注册；本机固定在 App 沙盒 `harness-mobile/workspaces/<uuid>` |
| 48 | 重命名工作区 | 是：`ChatStore+Workspaces.swift:61-88`（`workspace/rename`）；`LocalSidebarPage.swift:592-606` | 是：`AIHubDirectClient+Write.swift:123-131`；`RemoteConnectionState+WriteActions.swift:452-485`；`Root/HMRootRemoteWorkspaceList.swift:529-535` | A | 远程受 `files.write` 门控 |
| 49 | 删除工作区 | 是：`ChatStore+Workspaces.swift:91-101`（`workspace/delete`）；`LocalSidebarPage.swift:610-614` | 是：`AIHubDirectClient+Write.swift:134-140`；`RemoteConnectionState+WriteActions.swift:487-509`；`Root/HMRootRemoteWorkspaceList.swift:549-553` | A | 只删登记，保留目录/会话；远程删后会话落未分组 |
| 50 | 添加目录（多目录工作区） | 否：`ChatStore+Workspaces.swift:104-111` 明确抛「当前本机引擎不支持多目录工作区」（不伪造成功） | 是：`AIHubDirectClient+Write.swift:144-156`（`workspace/add-directory`）；`RemoteConnectionState+WriteActions.swift:511-547`；`Root/HMRootRemoteWorkspaceList.swift:538-541`；`plugin:lib/routes/mobile-api.js:1374` | R | 远程独有且已接；本机 DSH 0.3 无多目录 API |
| 51 | 目录浏览 / 新建文件夹 | 否：`AddWorkspaceView.swift:3,54` 只在固定沙盒根下建 UUID 文件夹，无目录浏览器 | 是：`AIHubDirectClient+Directory.swift:8-49`（`directory/roots、list、create`）；`RemoteAddWorkspaceSheet.swift:230-296,383-388`；`plugin:lib/routes/mobile-api.js:1364-1372` | R | 远程独有且已接；权限 `files.read` 可浏览、`files.write` 才能建 |
| 52 | 默认工作区 | 是：`ChatStore+Lifecycle.swift:87-95,152-170`（启动 `ensureDefaultWorkspace`，`workspace/create` + rename 为「默认工作区」，`defaultWorkspaceId`） | 否：无默认工作区概念；`session/new` 必须显式 `workspaceId`（`AIHubDirectClient+Write.swift:30-39`；`plugin:lib/mobile/session-new.js:49-59`）；App 远程仅在各工作区分组 `+` 新建（`Root/HMRootRemoteWorkspaceList.swift:572`） | B | 本机沙盒默认工作区是合理本机专属；远程由用户选工作区 |
| 53 | 最近目录 | 否：`AddWorkspaceView.swift` 无最近目录 | 否：`RemoteAddWorkspaceSheet.swift:230-296` 只有目录根/当前目录浏览，`plugin:lib/routes/mobile-api.js` 无 recent-dir 端点 | E | 两端都无「最近目录」；远程有目录浏览可作替代路径 |

### 1.6 其它

| # | 功能 | 本机支持（证据） | 远程支持（证据） | 分类 | 备注 |
|---:|---|---|---|---|---|
| 54 | 终端 | 否：无终端 UI/调用；`WorkbenchView.swift:235-248` 文件改动监控也只写「后续接入」 | 否：插件路由表无 terminal/pty 路由；`plugin:lib/routes/mobile-api.js:1572-1575` 注释明确「不暴露 shell」、`jobs/start` 恒 501 | E | 两端都无；远程插件有意不提供 shell |
| 55 | 文件工作台（浏览 / 预览 / 上下文 / 改动） | 是：`WorkbenchView.swift:4-6,259-270`（`workspaceFiles/list` + `session/projections`）；`ChatDetailView.swift:262,309`；`ChatStore+Workspaces.swift:124-189` | 后端有：`plugin:lib/routes/mobile-api.js:1289,1291`（`file/read`、`file/stat`）、`:1364-1372`（目录 list/roots/listing/create）、`:1568-1570`（file create/delete/rename）、`:1281,1284,1286`（session file/artifacts/archive）、`:1522`（write-body）；App 远程未接完整工作台：只接 `session/artifacts`+`session/file` 用于产出文件（`RemoteConversationStore+Attachments.swift:110-150`） | D | 远程后端文件 API 齐全，缺远程 Workbench UI |
| 56 | 产出文件预览 / 下载 / 分享 | 是：`ArtifactFiles.swift:93-94,546`（本机直接预览/分享） | 是：`RemoteConversationStore+Attachments.swift:110-150`（`session/artifacts` 查状态、`session/file` 下载临时副本）；`AIHubDirectClient+FileTransfer.swift:74-121`；`plugin:lib/routes/mobile-api.js:1282-1284`；共享 QuickLook/分享 | A | 远程只对会话声明过/工作区内的产出文件放行 |
| 57 | 扩展 / 插件管理 | 否：`ExtensionsView.swift:51-53` 仅占位「连接器、技能等扩展接入后会显示在这里」；`ExtensionsView.swift:24-25` 唯一功能是网搜设置 | 后端有：`plugin:lib/routes/mobile-api.js:1579`（`plugins`）、`:1635-1673`（`plugin/self*`、`plugin/market*`、`plugin/catalog`、`plugin/update*`）、`:1683-1722`（`extension/cards、action、data、dev、catalog`）；App 无远程调用 | D | 远程插件管理/扩展目录/开发包端点完整；App 两端都无对应 UI |
| 58 | 技能库 / 技能编辑 | 否：无技能 UI/调用 | 后端有：`plugin:lib/routes/mobile-api.js:1485`（`skills`）、`:1489-1495`（`skill/list、content、create、save、delete、trash、trash/restore`）；App 无调用 | D | — |
| 59 | 定时任务 | 否：无定时任务 UI/调用 | 后端有：`plugin:lib/routes/mobile-api.js:1551-1564`（`schedule/catalog、list、history、view、delete、create、update、pause、resume、run`）；App 无调用 | D | — |
| 60 | Git 管理（仓库 / 变更 / 提交 / 分支 / PR / 工作树） | 否：无 Git UI/调用 | 后端有：`plugin:lib/routes/mobile-api.js:1391-1445`（`git/repo、status、diff、log、show、branches、overview、stage、unstage、commit、checkout、push、commit-message、prs、pr/*、forge/*、worktree/*`）；App 无调用 | D | — |
| 61 | 会话媒体页 | 是：`ChatDetailView.swift:441`（`SessionMediaSnapshot(messages:)`）；`SessionInfoSheet.swift:237` 打开 `SessionMediaSheet`；`SessionMediaSheet.swift` | 是：`RemoteChatView.swift:605`（`store.remoteMediaSnapshot`）；`RemoteConversationStore+HistoryTimeline.swift:401`；共享 `SessionInfoSheet`/`SessionMediaSheet` | A | 仅显示已加载消息的媒体/文件/链接（`SessionMediaSheet.swift:704` 说明） |
| 62 | 本机通知（前台本地通知） | 是：`TaskNotifications.swift:475-485,586`（`UNUserNotificationCenter`）；`ContentView.swift:146-176`（本机完成/失败/待审批触发） | 是：`RemoteChatView.swift:664-675`（远程 turn/end 后本地通知）；共享 `TaskNotifications` 与设置 | A | 仅本地通知，不依赖 APNs；远程仅在会话页打开且收到实时流时触发（`SettingsNotificationsPage.swift:198`） |
| 63 | 本地元数据标签 / 工作区置顶偏好 | 是：`SessionLocalMetadata.swift:4-70`；`LocalSidebarPage.swift:113,257-260,306` | 是：`Root/HMRootRemoteWorkspaceList.swift:130,183,854-857`（同一 `SessionLocalMetadataStore`，按 `SessionLocalScope.remote(profileID)` 隔离） | A | 设计为仅本机 UserDefaults 存储、绝不写远程（`SessionLocalMetadata.swift:9-10`） |
| 64 | 侧边提问（不写入日志的一轮提问） | 否：无 UI/调用 | 否：`plugin:lib/routes/mobile-api.js:1528-1530` 明确返回 `side-question-unsupported`（宿主无「跑一轮不落日志」能力） | E | 两端都无；插件诚实拒绝 |

---

## 2. 分类汇总

> 行数按上表 64 个功能点统计；**R 类单列，不计入 A–E**。

- **A（两端都有 → UI 应统一）：32 项**
  - 会话：列表、历史分页、新建、切换、发送、停止、分叉、重命名、归档、取消归档、置顶/取消置顶、按工作区归属（#1-6,8-12,17）
  - 运行态：running/等待交互、审批、团队开关、用量统计、compact、标题同步（#18,19,23,26,27,31）
  - 输入：文本、图片（内联/分片）、非图片文件、草稿（#32,33,34,36）
  - 模型/配置：模型目录/切换/推理档、会话权限切换（#39,42）
  - 工作区：列表、创建、重命名、删除（#46-49）
  - 其它：产出文件预览/分享、会话媒体页、本机通知、本地元数据标签/工作区置顶（#56,61,62,63）
- **B（本机独有合理）：1 项**
  - 默认工作区（#52）
- **C（远程缺 → 隐藏 / 占位 / backlog）：3 项**
  - 删除会话/移入回收站（#13）、回收站列表/恢复（#14）、彻底删除（#15）——全部是**缺插件端点**，App 远程调用层也未实现。
- **D（远程后端有、App UI/调用层未接）：22 项**
  - 继续失败回合（#7）、搜索（#16）、排队/插话（#21）、子代理目录/续话/打断（#22）、goal（#24）、todo（#25）、导出会话（#28）、已读未读（#29）、APNs（#30）、@引用补全（#35）、斜杠命令菜单（#37）、语音输入/朗读（#38）、供应商配置（#40）、官方 DeepSeek Key（#41）、默认权限预设（#43）、Agent preset（#44）、web-search-free（#45）、文件工作台（#55）、扩展/插件管理（#57）、技能库/技能编辑（#58）、定时任务（#59）、Git 管理（#60）
- **E（两端都无）：3 项**
  - 最近目录（#53）、终端（#54）、侧边提问（#64）
- **R（远程独有且 App 远程已接，A–E 之外）：3 项**
  - 提问卡（#20）、添加目录（#50）、目录浏览/新建文件夹（#51）

---

## 3. 远程需补齐的 backend backlog（C 类，按影响基础会话管理程度排序）

本轮 64 项里真正的 C 类只有「删除/回收站」一个功能域（3 行），其余缺失能力要么远程后端已有（归 D），要么属于本机独有/两端都无（B/E）。

1. **C1 会话删除 / 移入回收站（#13）** — 影响最大。远程会话目前只能归档（归档 → 归档列表 → 取消归档），无法真正从列表移除或清理磁盘。缺在**插件端点**：`dsh-mobile-plugin@0.5.233` 的 `lib/routes/mobile-api.js` 没有 `session/delete`、`session/trash` 或等效路由；App 远程 `RemoteConversationStore` 也没有对应 client 方法，`RemoteChatView.swift:603` 把 `canTrash` 固定为 `false`。本机已有的 `@xrn1997/dsh-session-delete` 插件只 bundles 在 App 内，未进入远程插件。
2. **C2 回收站列表 / 恢复（#14）** — 缺在**插件端点**：没有 `trash/list`、`trash/restore`（或 `session/delete` 的 list/restore action）。App 远程也无回收站页面。
3. **C3 彻底删除 / purge（#15）** — 缺在**插件端点**：没有 purge action/路由；App 远程无二次确认与调用入口。

> 建议的插件侧最小闭环（与现有 `workspace/archive-session` 同风格、需 `files.write` 权限、带 requestId 幂等 + 逐条回执）：`POST /api/mobile/v1/session/delete`（移入回收站，返回 trashEntryId）、`POST /api/mobile/v1/session/purge`（不可恢复）、`GET /api/mobile/v1/trash`（列表）、`POST /api/mobile/v1/trash/restore`（恢复）。在此之前远程 UI 应继续隐藏删除/回收站入口，不摆假按钮。

---

## 4. 已有后端但 UI 未接（D 类）

按对聊天核心体验的影响排序：

1. **排队 / 插话（#21）**：插件 `session/send` 已支持 `mode=queue|steer` 且另有 `session/queue/update`（`plugin:lib/routes/mobile-api.js:1362`；`AIHubDirectClient+Messaging.swift:173-175,203` 客户端参数已留好），但 `RemoteConversationStore+SendDraft.swift:108-111` 因 `supportsBusySend=false` 直接拒绝，`:219` 固定 `mode:nil`。放开能力位即可接。
2. **子代理目录 / 续话 / 打断（#22）**：`session/children`、`subagents`、`subagents/prompt|interrupt`（`plugin:lib/routes/mobile-api.js:1257,1534,1538-1539`）全部未接，Swift 无调用。
3. **Goal / Todo（#24/#25）**：`/session/stats` 已经返回整包 projections（`plugin:lib/mobile/session-stats.js:27-53`），`session/goal` 也已有（`:1361`）；但 `RemoteConversationStore+ModelsPermissions.swift:250-261` 把 `goal` 置 nil、`todos` 置空，`:385-399` 的 goal 动作直接抛错。
4. **远程搜索（#16）**：`session/search` 已注册（`plugin:lib/routes/mobile-api.js:1317`），App 只在本地过滤已加载行（`RemoteConnectionDetailView.swift:40`，「不调用任何远端搜索接口」）。
5. **斜杠命令菜单（#37）与 @引用补全（#35）**：`commands` 目录（`plugin:lib/routes/mobile-api.js:1299`）与 `file-references`/`session-references`（`:1544-1545`）都在；`RemoteConversationStore+ModelsPermissions.swift:253-256,271-273` 把 `slashCommands` 固定为空、刷新为空实现。手输斜杠命令仍会经 `session/send` 被插件执行。
6. **Agent preset（#44）**：`agent-presets` 列表/read/copy/remove/default（`plugin:lib/routes/mobile-api.js:1320,1324-1329`）与 `session/new` 的 `agentPreset`（`plugin:lib/mobile/session-new.js:148-151`）已有；App 远程 `refreshAgentPresets`/`switchPreset` 空实现（`RemoteConversationStore+ModelsPermissions.swift:267-277`），`newSession` 只传 `workspaceId`（`AIHubDirectClient+Write.swift:30-39`）。
7. **设置面整体缺失（#40/#41/#43/#45）**：供应商与模型渠道、官方 DeepSeek Key/账号、默认权限预设、web-search-free 配置，远程后端都有 `host-settings*`、`llm/providers|models`、`channels*`、`credentials*`、`deepseek-account`、`model-meta*`（`plugin:lib/routes/mobile-api.js:1456-1481`）；但 App 的「设置 / 模型与供应商 / 扩展」入口只绑定本机 `ConversationStore`（`HMRootUtility.swift:34-42`、`ExtensionsView.swift:3-4,24-25`），远程无任何调用。
8. **语音输入 / 朗读（#38）**：`voice/*` 六条路由 + WS 流（`plugin:lib/routes/mobile-api.js:1779-1798`）齐全，App 仅占位（`ChatView+Composer.swift:417-427`）。
9. **导出会话（#28）与已读未读（#29）**：`session-log`/`session/archive`（`:1451,1286`）与 `session/read`/read-receipt（`:1300`，`plugin:lib/read-receipt.cjs`）都在；App 的「分享」是占位（`SessionInfoSheet.swift:405-416`），无已读上报/未读展示。
10. **APNs（#30）**：host 侧 `plugin:lib/mobile/push-notify.js` 已能按完成/失败/待处理走总控 APNs；App 无 APNs 注册与 token 上报（`SettingsNotificationsPage.swift:188-198` 明示未接入）。
11. **继续失败回合（#7）**：`plugin:lib/mobile/send-continuation.js:15-29`、`session-send.js:145-149,247-260` 已支持 `continuation:true` 空 content；App `sendMessage` 无该参数且拒绝空内容（`AIHubDirectClient+Messaging.swift:168-171,198-204`）。
12. **文件工作台（#55）**：`file/read`、`file/stat`、`directory/listing|create`、`file/create|delete|rename`、`session/file|artifacts|archive`、`session/write-body` 均已有（`plugin:lib/routes/mobile-api.js:1281-1291,1364-1374,1522,1568-1570`）；远程只接了产出文件的 artifacts/file 下载（`RemoteConversationStore+Attachments.swift:110-150`）。
13. **扩展 / 插件 / 技能 / 定时 / Git（#57-60）**：`plugins`、`plugin/market*`、`plugin/catalog`、`plugin/update*`、`extension/*`、`skills`、`skill/*`、`schedule/*`、`git/*` 端点齐全（`plugin:lib/routes/mobile-api.js:1391-1445,1485-1495,1551-1564,1579-1722`），App 无 UI/调用。

---

## 5. 能力位 / 权限门控事实

### 5.1 `AgentCapabilities`（View 的显隐依据）

定义在 `HarnessMobile/AgentBackend.swift:10-31`，字段与真实使用点：

| 能力位 | 本机 `.localDSH` | 远程 `.aiHubWritable` | 远程只读 `.aiHubReadOnly` | 真实门控示例 |
|---|---|---|---|---|
| `canSend` | true | true | false | `ChatView.swift:96-99` 发送按钮；`RemoteConversationStore+SendDraft.swift:96` 拦截发送 |
| `canStop` | true | true | false | `ChatView+Composer.swift:602`；`RemoteConversationStore+SendDraft.swift:574` |
| `canRespondApproval` | true | true | false | 审批卡交互（`RemoteConversationStore+SSE.swift:566`） |
| `canRespondQuestion` | true | true | false | 提问卡交互（`RemoteConversationStore+SSE.swift:627`） |
| `canSelectModel` | true | **false（默认值）** | false | `ChatDetailView.swift:410` 本机；`ModelPanelView.swift:237` 远程仅影响空态文案；`ChatView.swift:97-105` 远程因该位为 false 不要求已选模型才能发送 |
| `canEditGoal` | true | **false** | false | 本机 goal 条/命令；远程方法直接抛错（`RemoteConversationStore+ModelsPermissions.swift:385-399`） |
| `canManageTeam` | true | **false（动态）** | false | `ModelPanelView.swift:98`；远程仅当 `/session/stats` 返回 `projections.agentTeam` 时置 true（`RemoteConversationStore+ModelsPermissions.swift:236-247`），`cancel` 时重置 false（`RemoteConversationStore+Lifecycle.swift:348-351`） |
| `canOpenWorkbench` | true | false | false | `ChatDetailView.swift:262` 仅本机显示工作台入口 |
| `supportsLocalFileUpload` | true | false | false | `ChatView+Composer.swift:342-361,717`：决定「复制到本机 uploads」还是「上传电脑收件箱」文案/流程（远程走 `ComposerAttachmentSheet.swift:74-88` 另一分支） |
| `supportsSessionDelete` | true | false | false | `ChatStore+SessionDelete.swift:27-39` 探测 session-delete 插件；本机 `ChatDetailView.swift:418`；远程 `RemoteChatView.swift:603` 固定 `canTrash:false`（未用此位） |
| `supportsSessionRename` / `supportsSessionArchive` / `supportsSessionFork` | true | **false（默认）** | false | 远程分叉/置顶改用权限位单独门控（`RemoteChatView.swift:546-578`、`:637-662`），不读这些位；本机 `ChatDetailView.swift:397` 用 `supportsSessionFork` |
| `supportsLocalWorkspaceSetup` | true | false | false | `ChatView+EmptyState.swift:13` 本机欢迎页工作区选择/新建 |
| `supportsComposerAttachments` | true | true | false | `ChatView+Composer.swift:54-66,321`；`ComposerAttachmentSheet.swift:62-83` |
| `supportsFileAttachments` | true | true | false | `ChatView+Composer.swift:62,342-361`；`ComposerAttachmentSheet.swift:62-88` |
| `supportsBusySend` | true | **false** | false | `ChatView+Composer.swift:576` 决定生成中是否给排队/插话入口；`RemoteConversationStore+SendDraft.swift:108-111` 直接拒绝 busyMode |

补充事实：
- 本机 `ConversationStore.capabilities` 直接取 `LocalDSHBackend.capabilities = .localDSH`（`ChatStore.swift:7-9`、`AgentBackend.swift:76-79`）。
- 远程 `RemoteConversationStore.capabilities` 初始为 `.aiHubWritable`（`RemoteConversationStore.swift:89-90`），遇到 `403 permission-denied` 等降级为 `.aiHubReadOnly`（`RemoteConversationStore+Lifecycle.swift:478-481`；调用点 `RemoteConversationStore+SendDraft.swift:399,424,496,510,610-612`、`RemoteConversationStore+SSE.swift:77-81`）。
- 因此 `AgentCapabilities` 当前是「本机 vs 远程可写」两档实际值；**远程协议具备但 UI 未开的 D 项**（如排队/插话、goal、工作台）不能仅靠现有 `capabilities` 判断，必须新增独立能力位或按投影动态开启（`canManageTeam` 已是动态先例）。

### 5.2 `ChatTransport` 能力位（仅本机链路）

`WebEngine.swift:30-42` 定义 `defaultWorkspacePath` / `supportsSessionDelete` / `supportsLocalFileUpload`；协议默认值均为 nil/false（`WebEngine.swift:44-47`）。

- 本机 `WebEngineClient`（`WebEngine.swift:73`）：
  - `defaultWorkspacePath` → App 沙盒 `harness-mobile/workspace`（`:80-83`），用于本机默认工作区与本地路径守卫（`ChatStore+Sessions.swift:104-110`；`ConversationStore.isPathInCurrentAppData` 定义见 `ChatStore+Sessions.swift:24-32`）。
  - `supportsSessionDelete = true`（`:84`）：允许探测/调用内嵌 `@xrn1997/dsh-session-delete` 普通 HTTP 路由 `/api/dsh-session-delete-api/ping|apply|list|archive-list`（`ChatStore+SessionDelete.swift:21-24`）。
  - `supportsLocalFileUpload = true`（`:85`）：文件复制进本机工作区 `uploads/`（`ChatView+Composer.swift:713-753`）。
- 远程 `RemoteConversationStore` **不实现** `ChatTransport`；它走独立的 `AIHubDirectClient`（`AIHubDirectClient.swift:5-32`），所以上述三个能力位对远程无意义；远程是否有删除能力由插件路由是否存在决定（当前无）。

### 5.3 AI Hub 设备权限档（插件侧）

`plugin:lib/mobile/permissions.js` 是唯一真源：

- 十个权限位：`view`、`files.read`、`input`、`dispatch`、`approve`、`operate`、`files.write`、`transfer`、`manage`、`config`（`:30-41`）。
- 配对三档（`:46-53`）：
  - `readonly` = `[view, files.read]`（`:47`）
  - `approve` = `[view, files.read, approve]`（`:48`）
  - `full` = 全部十位（`:49`，默认档 `:53`）
- 路由→权限位映射（节选）：`session/send|stop|rename|read|select-model|model-option|team-mode|goal|queue/update` → `input`（`:312-323`）；`session/new|fork`、`subagents/prompt|interrupt`、`schedule/*`、`jobs/cancel`、`git/worktree/*` → `dispatch`（`:325-344`）；`approval/respond`、`question/respond`、`action-card/act` → `approve`（`:346-352`）；`workspace/*`、`file/*`、`git` 写 → `files.write`（`:384-415`）；`voice/transcribe|note|stream|speak|lexicon/learn` → `input`（`:369-382`）。
- App 侧如何读权限：配对凭据里的 `permissions` 数组 → `RemoteConnectionState.permissionSet` / `grantedPermissions`（`RemoteConnectionState.swift:120-133`），`permissionGranted(_:)` 返回 `Bool?`（未知为 nil，`:69-73`）。
- 实际 UI 门控：
  - 工作区写动作（重命名/删除/添加目录/新建会话）：`files.write` / `dispatch`（`Root/HMRootRemoteWorkspaceList.swift:207-222,509-553`）。
  - 置顶：`files.write`（`RemoteChatView.swift:546-560,618-620`）；分叉：`dispatch`（`:562-578,641-642`）。
  - 权限切换/模型切换会话级操作：依赖 `input` 在线门控，`RemoteChatView.swift:458-474,492-508`。
  - 审批/提问作答：插件要求 `approve`；`readonly` 档设备收到卡片也答不了（`plugin:lib/mobile/permissions.js:117-134` 注释与 `anyApprover`）。
- 注意：`RemoteConversationStore+SSE.swift:482-525` 等仍会展示来自 SSE 的审批/提问卡；若设备只有 `readonly`，作答会 403 并保留真实错误（卡片错误文案由 `approvalErrorText`/`questionErrorText` 展示），App 没有提前按 `approve` 位隐藏卡片——这是可改进的门控点。

---

## 6. 附：远程 App 实际调用面（核对用）

从 `AIHubDirectClient*.swift` 与各 `Remote*` 调用点确认，App 远程当前实际使用的是以下插件路径（前缀 `/api/mobile/v1/`）：

- 会话：`sessions`（含 `archived`/`fresh`）、`session`、`session/messages`、`session/step`、`session/turn-outline`、`session/turn-steps`、`session/attachment`、`session/artifacts`、`session/file`、`session/send`、`session/stop`、`session/delivery`、`session/new`、`session/rename`、`session/fork`、`session/models`、`session/select-model`、`session/team-mode`、`session/stats`、`session/stream`（SSE）
- 审批/提问：`approval/respond`、`question/respond`
- 工作区/目录：`workspaces`、`workspace/create`、`workspace/rename`、`workspace/delete`、`workspace/add-directory`、`workspace/archive-session`、`workspace/unarchive-session`、`workspace/pin-session`、`workspace/unpin-session`、`directory/roots`、`directory/list`、`directory/create`
- 上传：`upload/begin`、`upload/chunk`、`upload/finish`、`upload/abort`
- 连接/健康：`connection-info`、`health`

证据：`AIHubDirectClient+Read.swift:8-59`、`+Write.swift:8-156`、`+Messaging.swift:9-290`、`+Directory.swift:8-184`、`+FileTransfer.swift:72-121`、`+Stream.swift:17-97`、`RemoteConnectionState.swift:315,445-453`、`RemoteConnectionState+WriteActions.swift:286-570`、`RemoteConversationStore+SendDraft.swift:217-221,267,293`、`RemoteConversationStore+SSE.swift:21`。

其余插件路由（`agent-presets*`、`host-settings*`、`llm/*`、`channels*`、`credentials*`、`deepseek-account`、`commands`、`file-references`、`session-references`、`session/search`、`session/read`、`session/goal`、`session/queue/update`、`subagents*`、`session/children`、`schedule/*`、`git/*`、`skills`/`skill/*`、`plugins`/`plugin/*`、`extension/*`、`voice/*`、`session-log`、`session/archive` 等）在当前 App 远程代码中没有调用点，即第 4 节 D 类与 C 类 backlog 的范围。
