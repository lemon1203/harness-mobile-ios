# 源码地图（Source Map）

> **快速索引：每个文件负责什么、去哪儿找。** 更新于 2027-01-01（build 137 工作树实测）：**191** 个 App Swift + `HarnessMobileTests/` **17** 个测试 Swift = `check.py` 口径 **208** 个 Swift；App 无 >1,200 行文件（最大 `MarkdownView.swift` 1158 行，App 67,545 行，测试总 5,351 行；331 用例；build 137）。**build 136/137 过渡态**（build 137 为真机反馈的预取/前插卡顿与输入栏渐进模糊修复）：时间线默认改用 UIKit 非倒置 `UICollectionView`（`ChatView+UIKitTimeline.swift` 等 9 个新文件），旧 SwiftUI 有界窗口（`ChatTimelineWindow.swift`/`ChatView+Timeline.swift`/`ChatView+TimelineEvents.swift`/`ChatView+HistoryJump.swift`）与旧 `ChatTimelineWindowTests.swift` 本批保留为 `-legacyTimeline` 回退，下一批清理；`HMChatRowDisclosureStore.swift` 被 legacy 与新路径共用。
> 行数只作体量参考；带 `+` 号的文件（如 `ChatView+Composer.swift`）是从原大文件按职责拆出来的同类型 extension（纯移动）。

## 1. 一眼定位（按任务找模块）

| 我要找… | 先看这些文件 |
|---|---|
| App 入口 / 根壳 / 抽屉 / 根页 | `HarnessMobileApp.swift`、`ContentView.swift`、`HMSessionDeepLink.swift`、`Root/HMHalfDrawerContainer.swift`、`Root/HMRootHeader.swift`、`Root/HMRootContent.swift`、`Root/HMRootRemoteWorkspaceList.swift`、`Root/HMRootTypes.swift`、`Root/HMRootLastChatStore.swift`、`HMRootUtility.swift` |
| 聊天界面（本机/远程共用一套） | `ChatView.swift`、`ChatView+Timeline.swift`（legacy 分支）、`ChatView+TimelineEvents.swift`、`ChatView+Composer.swift`、`ChatView+ComposerAttachments.swift`、`HMBusyQueueStrip.swift`、`ChatView+EmptyState.swift`、`ChatView+HistoryJump.swift`、`ChatView+SlashCommands.swift`、`ChatTimelineSupport.swift`、`ChatOfficialVisibility.swift`、`ChatDetailView.swift`、`ConversationRows.swift`、`OfficialProcess*.swift`、`MessageBubble.swift`、`AssistantTurnFooter.swift`、`MarkdownTable.swift`、`ApprovalSheet.swift`、`QuestionSheet.swift`、`ChatHeaderComponents.swift`、`HMPresetPicker.swift`、`NewSessionWelcome.swift`、`RemoteDraftConversationStore.swift`、`CommandPaletteView.swift`、`HMInAppBrowserView.swift`、`ChatTimelineWindow.swift`（legacy 窗口，`-legacyTimeline` 回退，下一批清理） |
| 时间线 UIKit 列表 / 滚动引擎 / 行视图（build 136 默认路径） | `ChatView+UIKitTimeline.swift`、`ChatTimelineRowView.swift`、`HMChatRowDisclosureStore.swift`、`HMChatHostingCell.swift`、`HMChatListViewController.swift`、`HMChatListViewController+Anchoring.swift`、`HMChatListViewController+ScrollEngine.swift`、`HMChatTimelineListBridge.swift`、`HMChatTimelinePolicy.swift`；legacy 对照 `ChatTimelineWindow.swift` + `ChatView+Timeline.swift` + `ChatView+TimelineEvents.swift` |
| 发消息 / 停止 / 流式（本机） | `ChatStore.swift`、`ChatStore+DraftSend.swift`、`ChatStore+Events.swift`、`ChatStore+Process*.swift`、`ChatStore+History.swift`、`ChatModels.swift`、`ConversationStoreProtocol.swift`、`AgentBackend.swift` |
| 发消息 / SSE / 重连 / 翻页（远程） | `RemoteConversationStore.swift`、`RemoteConversationStore+SendDraft.swift`、`+SSE.swift`、`+HistoryTimeline.swift`、`+ProcessTimeline.swift`、`+ProcessTimelineLive.swift`、`+LiveHistoryFlow.swift`、`+ActivityProcess.swift`、`+Attachments.swift`、`+Lifecycle.swift`、`+ModelsPermissions.swift`、`+Goal.swift`、`+PermissionRecovery.swift`、`RemoteChatView.swift`、`RemoteChatDraftStore.swift` |
| 远程连接 / 配对 / 线路 / 工作区列表 | `RemoteConnectionState.swift`、`RemoteConnectionModels.swift`、`+WriteActions.swift`、`+Directory.swift`、`ConnectionRegistry.swift`、`AIHubPairingSheet.swift`、`AIHubQRScannerScreen.swift`、`AIHubQRScannerView.swift`、`RemoteNetworkLines*.swift`、`RemoteAddWorkspaceSheet.swift` |
| AI Hub 协议 / 加密 / 直连客户端 | `AIHubDirectClient.swift`、`AIHubDirectClient+*.swift`（11 个 extension）、`AIHubDirectModels.swift`、`AIHubDirectError.swift`、`AIHubQueueRules.swift`、`AIHubGoalRules.swift`、`AIHubCrypto.swift`、`AIHubSessionStream.swift`、`AIHubGzip.swift`、`AIHubPairingInvite.swift` |
| 审批 / 提问（远程）与本地审批 | `ApprovalSheet.swift`、`QuestionSheet.swift`、`ChatStore+Lifecycle.swift`、`ChatStore+Events.swift`、`RemoteConversationStore+SSE.swift` |
| 设置 / 模型 / 供应商 / 权限 / 推理档 | `SettingsView.swift`、`SettingsDetailPages.swift`、`SettingsUIKit.swift`、`AppSettings.swift`、`TypewriterSpeed.swift`、`ProvidersView.swift`、`OfficialDeepSeekEditorView.swift`、`ProviderEditorView.swift`、`FetchModelsView.swift`、`ModelConfigView.swift`、`ModelProviderSupport.swift`、`ModelPanelView.swift`、`PermissionPickerView.swift`、`EffortStardustSlider.swift`、`HMPresetDisplay.swift`、`HMPresetPicker.swift` |
| 会话管理（侧栏 / 标签 / 回收站 / 归档 / 媒体 / 通知） | `LocalSidebarPage.swift`、`SessionManagementView.swift`、`SessionDeleteConfirmSheet.swift`、`SessionInfoSheet.swift`、`SessionMediaSheet.swift`、`SessionTagEditorSheet.swift`、`SessionLocalMetadata.swift`、`SessionSearchRules.swift`、`TaskNotifications.swift`、`SessionDrawer/*` |
| 图片 / 附件 / 预览 / 工作台 / 网页搜索设置 | `ImageAttachment.swift`、`ImagePreviewView.swift`、`CameraPicker.swift`、`HMDocumentPicker.swift`、`RecentScreenshotCoordinator.swift`、`ArtifactFiles.swift`、`RemoteAttachmentCache.swift`、`WorkbenchView.swift`、`WebSearchSettingsView.swift`、`WebSearchEngineSpecs.swift`、`ExtensionsView.swift` |
| 本机引擎 / 官方 API 适配 / 诊断 | `NodeHost.swift`、`WebEngine.swift`、`Diagnostics.swift`、`LocalConnectionDiagnostics.swift`、`KeychainStore.swift` |
| 主题 / 通用组件 / Markdown | `Theme.swift`、`MarkdownView.swift`、`MarkdownTable.swift`、`HMMarkdownParser.swift`、`HMMarkdownBlockCache.swift`、`HMStreamReveal.swift`、`TypewriterSpeed.swift`、`SidebarComponents.swift`、`InteractivePopGesture.swift`、`LaunchStatusView.swift` |
| 自动检查 / 搬移校验 / 回放 | `tools/dev_checks/check.py`、`tools/dev_checks/verify_pure_move.py`、`HarnessMobile/DevChecks/official_process_replay.py`、`HarnessMobile/DevChecks/remote_terminal_replay.py`、`HarnessMobile/DevChecks/timeline_window_replay.py`、`HarnessMobile/DevChecks/markdown_table_replay.py`、`HarnessMobile/DevChecks/official_visibility_replay.py`、`HarnessMobile/DevChecks/stream_reveal_replay.py`、`HarnessMobile/DevChecks/queue_actions_replay.py`、`HarnessMobile/DevChecks/goal_projection_replay.py`、`HarnessMobile/DevChecks/permission_recovery_replay.py`、`HarnessMobile/DevChecks/session_running_sync_replay.py`、`HarnessMobile/DevChecks/archived_list_resilience_replay.py`、`HarnessMobile/DevChecks/perf_drawer_sheet_replay.py`、`tools/bark-bridge/`（Bark 通知本机桥，build 134）；12 套 replay 为本地/门禁手跑，CI 只跑 check.py + `xcodebuild test` |
| 引擎/补丁（Node 侧） | `nodejs-project/main.mjs`、`nodejs-project/container-path-repair.mjs`、`nodejs-project/patches/web-ios.yml`、`nodejs-project/patches/ensure-web-search-free-profile-patch.mjs`、`nodejs-project/patches/plugins/ios-runtime/*.mjs` |

## 2. 文件索引

以下按模块列出 `HarnessMobile/` 下全部 **191** 个 Swift 文件；行数为 2027-01-01 实测（build 136 工作树）。

### 2.1 入口 / 根壳 / 根页 / 全局 UI 基础

| 文件 | 行数 | 职责 |
|---|---:|---|
| `HarnessMobileApp.swift` | 115 | App 入口：窗口/外观设置与根控制器安全区 |
| `HMSessionDeepLink.swift` | 45 | **build 134 新增（Foundation-only，编入 XCTest 闭包）**：`harnessmobile://session?id=<sessionId>` 深链解析/生成（scheme/host 大小写不敏感、query 名大小写敏感、id percent-decode/encode、`+` 字面量、空/缺失/其它 host/子路径拒绝；`sessionID(from:)`/`makeURL(sessionID:)`） |
| `ContentView.swift` | 1089 | 根视图（1089 行；build 134 深链：`.onOpenURL`→`handleIncomingDeepLink`、冷启动 `pendingDeepLinkSessionID`（onAppear/onChange 消费）、`orderedDeepLinkProfiles`/`resolveDeepLinkProfileID`（当前远程档案优先→其余→必要时 `ensureLoaded` 二轮）、命中复用 `openRemoteNotificationDestination`、未命中安全降级；通知点击 `openRemoteNotificationDestination` 加导航 token 守卫；build 132 RootSharedStores 透传盒持有 remoteDrafts/rootSearch/metadata，ContentView 不再整体订阅三者）：来源切换、抽屉/全屏页、启动恢复门控 `isRestoringLastChat`（!didAttemptRestore/本机/远程/通知目的地 in-flight；未判完显示 LaunchStatusView）、`destinationRestoreInFlight`、`RootRuntimeHandle` 引用盒（healthProbeTask/autoSelectTasks 移出 @State，sheet 关闭判定帧/onDismiss 零 @State 写入）、`HMRootSheetHost` overlay、线路/新建工作区 onPresence/onDismiss、2s /health 探测、自动选线、通知目的地；build 135：注入 onRunningChange→setLiveRunning（根页行运行环 live 覆盖）、抽屉打开延迟一次 refreshListQuietly、根级 sheet 开合停/重启健康探测 |
| `Root/HMHalfDrawerContainer.swift` | 909 | 半页抽屉容器：safe area、键盘隔离、抽屉手势动画；build 135：`HMDrawerScrollGate`（拖动期间只禁用底层 UIScrollView pan，只恢复自己关的）、`HMDrawerHosted`/`HMDrawerHostedBox` Equatable 宿主盒（不再逐帧 updateUIViewController/rootView 重设）、手势+@GestureState 收进 `HMDrawerSurface`（根 body 不逐帧重算）、`drawerOwnsKeyboard` 语义不变、syncDrawerState 仅跟踪/重叠时 resetOverlap、handleKeyboardFrame 改走正常动画 |
| `Root/HMRootHeader.swift` | 456 | 根页头部：来源行（本机蓝 laptopcomputer / 远程靛 desktopcomputer 30 彩 tile、17 标题、14 绿点状态/延迟 ms）+ 搜索/标题行 |
| `Root/HMRootContent.swift` | 283 | 根内容区：工作区节头 15 medium + 本机/远程列表 + 底部两簇玻璃胶囊 + 无模型引导卡（彩色 tile） |
| `Root/HMRootRemoteWorkspaceList.swift` | 1048 | 远程工作区/会话列表（复用 HMSidebarWorkspaceHeader、排重旧 remoteGroupHeaderButton、空提示共享、50pt 对齐）；build 132 RemoteListSnapshot/RemoteRowAccess 快照（groupedAll/归档集/titles/置顶/分组/权限各一次）；build 135：行运行态=列表快照 running || 聊天页 live 覆盖、归档运行判定同口径、移除主列表全宽 archived 警告、`.onlyArchived` 无可用数据时在归档区域显示真实原因+重试（只重取 archived） |
| `Root/HMRootTypes.swift` | 59 | 根页数据类型：来源/归档筛选/持久化 |
| `Root/HMRootLastChatStore.swift` | 50 | 上次会话记录（仅 id，不存正文/凭据） |
| `Root/HMRootSheetHost.swift` | 143 | 根级 sheet 轻量宿主（143 行）：HMRootSheetState + HMRootSheetHost + `HMRootSheetDismissFlag`/`HMRootSheetRuntime` 普通引用盒（关闭判定帧零 @State 写入、不重算宿主/rootView）；仅观察 sheets+registry 的 Color.clear overlay；线路/新建工作区 sheet；presentedLinesProfileID 关闭动画保持内容；onDismiss 才清；linesDismissing 传 sheet；新建工作区传 dismissal（每次呈现新旗标） |
| `HMRootUtility.swift` | 154 | 根级弹层：HMRootAddWorkspacePresentation / HMRootUtilitySheet / RootProvidersPage / HMRootUtilityOverlay |
| `AddWorkspaceView.swift` | 105 | 本机新建工作区（沙盒文件夹 + 官方 workspace/create + rename；HMSheetCloseButton + HMSettingsTextField） |
| `RemoteAddWorkspaceSheet.swift` | 924 | 远程专用新建工作区 Sheet（目录浏览/新建/登记；HMSheetCloseButton + HMSettingsTextField + 内卡 18 + 字号放大）；build 135：dismissal 关闭判定旗标（HMRootSheetHost 引用盒持有）后所有在途回写短路，逻辑不变 |
| `LaunchStatusView.swift` | 146 | 启动状态页（146 行）：新增 `restoringLastSession: Bool=false` → `.running` 分支恢复中显示 spinner+「正在恢复上次会话…/马上回到上次离开的会话」；`.started/.failed` 不变 |
| `InteractivePopGesture.swift` | 430 | 全屏页左缘右滑返回（UIKit 交互手势） |
| `SidebarComponents.swift` | 109 | 本机/远程侧栏共用组件：HMSidebarRowLayout（50pt 对齐）/ HMSidebarWorkspaceHeader（28 彩色确定性 tile、16.5 名称、14 计数）/ HMSidebarEmptyHint（14 secondary） |
| `HMSheetCloseButton.swift` | 25 | sheet 关闭钮共享组件（leading 44pt xmark / 双层 Circle 热区 / Haptic） |
| `HMSheetDismissState.swift` | 17 | 子 sheet 关闭中环境闸门（17 行）：EnvironmentValues.hmSheetDismissing 默认 false（SessionInfoSheet 冻结 detent/暂停运行环；Permission/Model guard 回写） |
| `Theme.swift` | 664 | 主题令牌：颜色/圆角/触感/按压样式/通用按钮与组件（radiusM=18、HMSheetMetrics page 容器 16/12/24/16、HMGlassCapsuleModifier(interactive:)、HMNotice(onClose:)、HMIconTile 默认 32/14）；build 137：`HMSegmentedPicker` 新增 `usesElevatedSelection`（灰底行胶囊上选中项用 `fillStrong`，其它调用默认 `accentSoft` 不变） |
| `Diagnostics.swift` | 61 | 本机诊断日志读取与脱敏 |
| `LocalConnectionDiagnostics.swift` | 60 | 本机引擎握手/初始化失败诊断记录（脱敏写 engine.log + UserDefaults 兜底） |
| `KeychainStore.swift` | 95 | Keychain 存取（API Key/茶话间密码/AI Hub 凭据） |

### 2.2 聊天界面（本机/远程共用 ChatView 及组件）

| 文件 | 行数 | 职责 |
|---|---:|---|
| `ChatView.swift` | 462 | 统一聊天页（462 行，build 130 加单一时钟 `dayClock`/`hmDayStart` 环境）：sheet 呈现注入 `hmSheetDismissing`（showModelPanel !showModelPanel / showPermissionPicker !showPermissionPicker）；build 133 bottomColumn 第 6 槽门控改 `if showsPendingBusyStrip`（`ChatView+Composer` 定义：supportsBusySend &&（本地 pending 非空 || queuedBusyItems 非空））；build 135：`HMPermissionPanelInfo` 加 `isLoading`/`loadErrorMessage`、`onPermissionPanelOpened` 参数（权限空态/按需重试）；build 136：UIKit 时间线接线——新增 `@State uikitTimelineDisclosure`（`HMChatRowDisclosureStore`）/`uikitPlanCache`（`HMChatTimelinePlanCache<Store>`）/`uikitCommandRequest`/`uikitCommandSerial`/`uikitPullArmed`，body 按 `HMChatTimelineFeature.useUIKitList` 选 `uikitMessagesArea` 或 `legacyMessagesArea`（两分支状态互不影响）；build 137：`HMComposerBackdrop` 背景显式 `.ignoresSafeArea(.container, edges: .bottom)` 覆盖 home indicator 区域 |
| `ChatView+Timeline.swift` | 878 | timeline 主视图（878 行；**build 136 起为 legacy 分支**：`messagesArea` 更名 `legacyMessagesArea`、`syncRunningStatusHold` 改 internal 供新路径复用，其余逻辑未动；新路径行渲染见 `ChatTimelineRowView.swift`；build 134 拆出 `ChatView+TimelineEvents.swift` 331 行，纯移动）：contextVisibility→visibleIndices→visibleRows/visibleRowIDs 单源；隐藏行不进 ForEach；`officialContext` 对不在 assistantIDs 的纯过程助手行（空正文/无图/非流式/无 turn-tail footer）返回全 false context（build 126，不进 ForEach 不吃 flowGap）；drawnIDs 仅可见行+visibleKey；pinsToBottom 按可见行；首可见行 anchorID override；hideNonFinalReplies 契约；renderRangeClosingTurn(turns/isUserRow) 渲染范围扩到 turn 尾；footerRowID 传 officialContext；`runningShowsDivider`（build 128：无可见行/role==user 且非 isUserAnchor/或 user-anchor 无 showPrefix·showHeader → false；role!=user → true；不再用 liveActivityAbove）；running 行 offset -4（视觉间距 12、布局 32）；`completionAddsTrailingReplacement`=assistant+isTurnTail+(footer!=nil || trim 非空)；构造 `HMAssistantTurnFooterConfig`（message.footer/copy/copied/onCopy）传 ConversationRowHost；minHeight 帧底对齐、首屏 reveal 6×40ms、trimTail 门 v2、MessageBubble 合并保留；build 127：`officialContext` 用 `settings.presentationPolicy(for:)` + `snapshot.stepDeferCollapse(for:policy:)`（next-input/最新轮/无待回声输入）+ `OfficialTurnHeaderPresentation.displayState`，context 携带 `stepDeferCollapse` 传两处 `OfficialFlowItemsView`；build 128：live interleaved 用户行作为实时过程组锚点（segment=assistantIDs.count，组渲染在用户气泡之后）、最后助手行 suffix 让位；ChatBottomFollow 传 `pin` 同帧贴底 `pinBottomSynchronously()`；build 135：leading 统一接线、真实拖动靠近顶部自动连续展开、远程到已加载头部自动续页（automatic）、`expandOlderWindow` 只向上/透传 anchorID、loadOlderPart |
| `ChatView+TimelineEvents.swift` | 331 | **build 134 拆出（纯移动）**：时间线事件与滚动（生命周期/键盘/场景事件、窗口滚动、回底、复制/画廊、older 分页；`HMBackToBottomBreathing` 随唯一使用者） |
| `ChatView+Composer.swift` | 652 | composer（652 行；build 134 拆出 `ChatView+ComposerAttachments.swift` 432 行，纯移动；`pendingBusyStrip`/`showsPendingBusyStrip` 仍在主文件）：attachButton 生成中可加附件（supportsBusySend 且非 busySendInFlight）；model/permission chip 生成中可点（permission !isReady、model !composerActive||!isReady）；agentChip 保持生成中禁用；build 133 `pendingBusyStrip` 薄包装 `HMBusyQueueStrip`（本地 pending + 权威 queued 项）、`showsPendingBusyStrip = supportsBusySend && (本地 pending 非空 || queuedBusyItems 非空)`；busyModeChip 挂载（切回默认 nil）；sendOrStopButton 三态；permissionControl 已删；build 135：chip 点击调 `onPermissionPanelOpened`（远程打开面板按需重试权限加载） |
| `ChatView+ComposerAttachments.swift` | 432 | **build 134 拆出（纯移动）**：附件职责（图片/文件托盘、截屏 chip、相册/相机/截屏导入、文件导入与 uploads/ 复制、文件名净化/去重/大小文案、`composedPromptText`） |
| `HMBusyQueueStrip.swift` | 278 | **build 133 新增**：bottomColumn 第 6 槽排队条统一视图（本机/远程共用）：本地 optimistic 行只读；远程 `queuedBusyItems` 行在实时流在线+能力位时提供行内 `编辑`（纯文本项专享；行内 16/r10 `HMColor.field` 预填、取消/保存、保存中进度）/`提前插话`（仅 isSending）/`撤回`（danger）小胶囊（28 视觉+负 padding 44 热区）；撤回/插话在途显示「处理中…」并禁用其余动作；动作全部复用既有 r18/22 glyph/14 字行视觉；失败交给 store 统一错误横幅；行级 a11y 有按钮时 `.contain`、无按钮 `.combine` |
| `ChatView+EmptyState.swift` | 147 | 空态/远控空态/本机欢迎页/工作区卡/错误横幅 |
| `NewSessionWelcome.swift` | 341 | 新建会话欢迎页（模式/工作区 44pt 玻璃交互胶囊 14 medium；建议 chips 玻璃交互胶囊 44 + 禁用 0.4；picker 22 圆角/maxW300/行 44/行标题 16.5 medium/节头 15 medium/空态 14 secondary；reduceMotion） |
| `ChatView+HistoryJump.swift` | 226 | 轮次定位（focus/applyRemoteAnchorScroll/performJumpScroll/defer 恢复）+ beginRemoteOlderLoad（锚行 screenY 收敛、行几何缺失 compensateGrowthFrom 兜底、入口 resetOlderGate）；build 135：`beginRemoteOlderLoad(automatic:)` 手动入口清 gate、自动续页不清；加载成功立即 `expandOlderWindow` 展开新页紧邻锚行 16 行（锚定+隔帧裁尾）后 restoreAnchor/compensate；手动下拉/顶部按钮/错误重试保留 |
| `ChatView+SlashCommands.swift` | 126 | 斜杠命令面板筛选、命令反馈条 |
| `ChatDetailView.swift` | 360 | 本机聊天详情壳（360 行）：`.sheet(item:$activeSheet)`/ModelPanel sheet 注入 `hmSheetDismissing`；SessionInfoSheet 传 modelPanel；旧 follow-up 兜底保留 |
| `ChatTimelineSupport.swift` | 978 | 时间线滚动/跟随/触发器（978 行；legacy 路径用）：ChatBottomFollow 视口变高·拖动收键盘 idle·内容收缩补滚/ChatLoadOlderTrigger·ChatAutoOlderPageTrigger/ChatTimelineAnchor 底对齐/ChatWindowMoreTrigger 下行闸门；build 135：删「还有 N 条更早消息，继续上滑展开」/整行 loading 文案，新 `HMOlderLoadingRow` 36pt 小 spinner、无内容占位 32pt、错误卡+重试保留；`ChatLoadOlderTrigger`/`ChatAutoOlderPageTrigger` 去 settled、fire=near+armed+!cooling、40ms 稳定拍；ChatOlderLoadGate 状态在 ChatTimelineViewport/Window（见该行）；snapshot 新增预计算 `turns`/`isUserRow`/`footerRowIDByTurn`+`footerRowID(forTurn:)`；flow/header/segments/finalReply 记忆化；observeGrowth cap1/compensateGrowthFrom；build 127 snapshot 另存 `latestTurn`（最后一个带 turn 的消息）与 `hasPendingTranscriptEcho`（最新带 turn 消息之后出现的任何用户行：乐观/待回声/远程 user/message 不带 turn 的已回声行）+ `stepDeferCollapse(for:policy:)`；build 128 ChatBottomFollow 增 `pin` 回调（contentDelta>0 且跟随时先同帧同步贴底再异步 follow）；build 136：`ChatTimelineRenderSnapshot` 预计算 O(1) 索引 `lastUserMessageIndex`/`lastAssistantMessageIndex`/`assistantMessageIndexByTurn`/`lastAssistantReplyIndexByTurn` 与查询 `assistantMessageIndex(for:turn:)`/`assistantMessageIndex(forIDString:turn:)`/`lastAssistantReplyIndex(forTurn:)`（旧线性 API 保留；`ChatTimelineWindow` 窗口/触发器仅 legacy 使用） |
| `ChatOfficialVisibility.swift` | 106 | 助手回复可见性纯逻辑（106 行）：visibleAssistantIDs（footer/turn-tail 行 → finalReplyID → assistantIDs.last）、hasVisibleContent、isContentlessAssistantRow(text:imageCount:showsFooter:isStreaming:)（纯过程助手行按官方 hidden，build 126）、renderRangeClosingTurn(turns:isUser:) 按 turn 收尾 |
| `HMHeaderBlurView.swift` | 215 | 顶部渐进模糊（OpenCode 同款 UIVisualEffectView + CAFilter variableBlur + 1px mask ramp） |
| `ChatTimelineWindow.swift` | 703 | **legacy（build 136 起仅 `-legacyTimeline` 回退；默认路径不再使用，下一批清理）**：有界窗口状态机 + `ChatOlderLoadGate`（build 135 重设计：near/armed/cooling；`.interacting` 武装、`.decelerating` 保持、`.idle`/`.animating` 解除；takeFire 只置 cooling 不解除 armed；160ms 冷却后仍 near && armed 可连续 fire；near 只登记、不武装）+ 行几何 `rowExtents` + 锚点残差收敛（`anchoredAbove`/`convergeAnchor`/`restoreAnchor`）+ `observeGrowth cap1`/`compensateGrowthFrom` + `focusedFirst/hasFocusAnchor` trimHead 保护 + trimTail 让路门 v2 估算 + `expandUp(anchorID:)`（只向上） |
| `ChatMetrics.swift` | 58 | 会话页排版令牌（字号/行距/间距） |
| `ChatHeaderPanels.swift` | 4 | 旧锚定面板残留（`HMChatModePanel`/`HMChatHeaderPanel`/`HMChatPanelCloseButton` 已删，仅迁移注释/import；可删除） |
| `ChatHeaderComponents.swift` | 168 | 聊天 header：左玻璃圆/中标题胶囊（标题+副标题 tail 截断）/右更多；三控件间距 10 |
| `CommandPaletteView.swift` | 421 | 命令反馈条/斜杠命令面板/Goal 面板（`PresetPickerSheet` 已删；`GoalActionSheet` 写操作按 `canEditGoal` 门控、只读 `HMNotice(.info)`）；build 135：远程 Goal/Todo 投影复用现有 Goal 条/Todo 面板/Goal 动作槽（组件未改） |
| `ComposerAttachmentSheet.swift` | 214 | 附件托盘（build 135 按 v1.14 ④ 现行 sheet 规范统一；build 137 修正底色）：原生 sheet 表面 + inline 标题 + leading `HMSheetCloseButton`；媒体行/斜杠命令行/图片质量块改用与 `SessionInfoSheet` 相同的 `HMSheetRowFill` 灰色行胶囊（r20；不再用深色 `HMSettingsGroup`）；`HMSettingGlyph` 22 槽/标题 16.5 medium/副文 14、`HMSettingControlBlock`+`HMSegmentedPicker(usesElevatedSelection: true)` 图片质量、footer 14 regular 不再被 home indicator 裁切；生成中可加附件（supportsBusySend 且非 busySendInFlight）；footerNote 忙发真实口径、忙发隐藏斜杠命令卡；功能/入口/文案语义不变 |
| `MessageBubble.swift` | 160 | 本机助手正文列（160 行）：尾部薄包装委托 `HMAssistantTurnFooter`（footer/copyOnly）；`if !isStreaming` 完成帧起容器占真实高度，仅 `revealSettled` 控 opacity/allowsHitTesting/accessibilityHidden（125 P1-2）；`@State revealSettled` 初值 !isStreaming、isStreaming→true 重置、空文本收尾 true、onRevealSettled；单实例同 id（121 P1）；HMMarkdownText 传 onRevealSettled；activity 区/用户行不变；build 136：可选 `externalActivityChoice`/`externalImagesExpanded` 绑定与 `externalRevealBox: HMRevealBox? = nil`（只透传注入的揭示状态盒，经 `HMRevealBox` 别名不直接引用 `HMStreamRevealBox`；默认 nil 旧行为不变） |
| `AssistantTurnFooter.swift` | 276 | 共享助手回合尾部（276 行，build 130 加 `HMDayChangeClock`/`hmDayStart` 日切令牌，Footer 与 Sheet 读环境时钟）：HMAssistantTurnFooterConfig + HMAssistantTurnFooter 官方单行（复制→数据库用量 pill→时间；负 padding 28×44 命中；footer nil 只复制）；TurnUsageDetailSnapshot/Sheet（只真实 totalTokens/time）/hmFormatMessageClock；本机 MessageBubble 与远程富行尾行共用 |
| `ApprovalSheet.swift` | 294 | 审批弹层（inline 标题、48/r13 图标块、`HMButtonStyle` 50 主/危险按钮固定底部 `safeAreaInset`、错误 `HMNotice(.error)`） |
| `QuestionSheet.swift` | 415 | 提问 Sheet（HMSheetMetrics/内卡 r18/输入 16 r10 field/错误 HMNotice/单选多选/自定义/跳过） |
| `GoalBarView.swift` | 76 | 输入区上方目标栏（r18/22 图标槽/间距 10/中文 `phaseText`/15 medium 标签/14 medium 正文） |
| `TodoPanelView.swift` | 140 | 待办列表面板（r18/22 进度槽/折叠头 50/15 medium/项 14 只读状态图标、不画 checkbox） |
| `SessionStatsBar.swift` | 155 | 底栏统计条（会话 X tok / 轮次步数 / 速度 / 缓存命中 / 上下文占用；窄屏缩字） |
| `StatsOverlayView.swift` | 399 | 统计格式化与明细弹层 |
| `OfficialProcessPresentation.swift` | 959 | 官方过程展示语义（959 行）：流程/折叠/文案/时长/状态映射；build 127：`OfficialCollapseTiming`（completion/next-input + 官方 zh 标题）、`OfficialStepGrouping`、`OfficialPresentationPolicy`（foldCompletedTurns/stepGrouping/liveProcessDetail/settledReasoningPreview/programCallsOpen + `stepRunsGrouped` 镜像官方 step-process.ts）、`OfficialWorkStepsMode.policy(collapseTiming:foldedReplies:)` 四档 POLICIES 矩阵、`OfficialReasoningPreview`（firstLine/latestCompletedParagraphFirstLine/summary 去 '**'/preview 条件）、`OfficialTurnHeaderPresentation.displayState`（verbose 不可折叠默认展开 / defer 默认展开） |
| `OfficialProcessViews.swift` | 958 | 官方过程视图（958 行；build 136：`OfficialFlowItemsView`/`OfficialProcessGroupView`/`OfficialGroupBody`/`OfficialReasoningRowView`/`OfficialToolRowView`/`OfficialInlineDiffView` 增加可选 `disclosure: HMChatRowDisclosureStore?`+`disclosureScope` 或 `externalOpen`/`externalExpanded: Binding<Bool>?`（默认 nil/内部 @State 行为不变），供行视图外置展开状态。build 130 shimmer 30fps+暂停、retry 静止不挂 4Hz 时钟）：OfficialRunningStatusView 文字 12*scale + lineSpacing(8)、glyph16/spacing6/minHeight32 保留；`showsDivider: Bool=false` → overlay 0.5px HMColor.hairline offset -4（间距内不占高、命中禁用、a11y 隐藏）；hold 整行 opacity 0 含线；build 127：`stepDeferCollapse` 透传，组头/正文由 `stepRunsGrouped(policy.stepGrouping, turnOpen: timeline.isOpen, deferCollapse:)` 决定（`showsHeader=grouped`，`bodyIsFlat = !grouped`）；运行中未 closed 且 `liveProcessDetail` 时标题 `label · runningDetail`（空不加）；`OfficialReasoningRowView` 折叠标题「思考 · summary」（running 最近完成段首行 / settled 首行、去 '**'、展开无预览、settled 由 `settledReasoningPreview` 门控）；programCallsOpen 仅作策略字段（无 subCalls 数据 → N/A 不造假） |
| `ConversationActivityBlock.swift` | 33 | ChatView 实时活动块宿主（ActivityBlock） |
| `ConversationActivitySupport.swift` | 372 | 活动推理/工具摘要/状态规范化辅助 |
| `ConversationActivityViews.swift` | 638 | 本机/远程统一过程块视图（摘要/步骤/详情） |
| `ConversationRows.swift` | 773 | 远程/共享会话行（773 行）：build 136 增可选 `externalActivityChoice`/`externalImagesExpanded` 绑定（`ConversationRowView`/`ConversationRowHost`/`ConversationMessageRowView`，默认 nil 内部 @State 不变；build 136 富行 `ConversationRowHost` 流式 revealBox 仍未注入，遗留）；ConversationRowView/ConversationRowHost/ConversationMessageRowView 可选 `footerConfig: HMAssistantTurnFooterConfig? = nil` 透传；助手回合尾行富行改用共享 `HMAssistantTurnFooter`（官方单行：复制完整正文/数据库用量 pill/时间；footer.totalTokens/time 真实；usageDetail per backend）；非尾 metadata 行保留旧 metaLine；其它行/活动/图片占位不变 |
| `ConversationUIModel.swift` | 298 | 协议无关聊天展示模型（Row/Activity/Image 等） |
| `LocalChatUIMapper.swift` | 75 | 本机 ChatMessage/ActivityItem → 统一展示行 |
| `RemoteHistoryUIMapper.swift` | 357 | 远程 RemoteHistoryItem → 统一展示行（build 126：assistant 消息图片只用正文 blockImages + unavailableImages，工具结果图不显示；user 仍用 item.images） |
| `EffortStardustSlider.swift` | 337 | 推理等级滑条（HMEffortSlider） |
| `MarkdownView.swift` | 1158 | Markdown 样式/行内渲染/视图（1158 行；build 136：已落定/非揭示快速路径——`HMMarkdownText` 新增 `RenderCache`（按 text 缓存 blocks/渲染项/prose 组合 AttributedString，combined key 含 chatFontScale）、`usesSettledFastPath`（非流式且 `!revealBox.isRevealing`；曾 sync 的行要求 `revealSyncedKey == text`）+ `settledRenderedBlocks`/`settledRenderItems`/`settledPlan`（不 `makePlan`、不构造揭示单元/不算 charCount、不 `revealBox.sync`；落定分支与 `renderedBlocks` 一致，原子块仍 `HMBlockArrivalFade(arriving:false)`）；流式尾行/排水仍走 `renderedBlocks`（`revealBox.sync` 字面保留）；流式中间版本 blocks 只进增量环、落定 `promoteSettledBlocksIfNeeded` 补写全文缓存；新增 `externalRevealBox: HMRevealBox?` 注入（`@State revealBox` 初值取注入盒，nil 时内部创建一次）；`HMRevealBox = HMStreamRevealBox` 类型别名；build 133：`.environment(\.openURL, OpenURLAction)` 仅接管 host 非空 http(s)（inAppSidebar→`.sheet` HMInAppBrowserView（SFSafariViewController），defaultBrowser→UIApplication.open，其它 scheme .systemAction、无 host .discarded）；渲染：仅原子块 table/code/rule 套 HMBlockArrivalFade，prose/list/quote 直出不淡入不移位；build 130 把块解析/检查点拆到 HMMarkdownParser.swift、块缓存拆到 HMMarkdownBlockCache.swift）：HMMarkdownStyle 令牌 + HMMarkdownInline/HMMarkdownInlineCache（行内样式缓存 + 文件名强调色）+ HMMarkdownText（P0-C：resolveBlocks 按 HMMarkdownTextPolicy.parseMode(isCached:incrementalMatch:utf8Count:isStreaming:) 分流——asyncBlocks 同 text 命中 / 全文缓存 / 有收益字节前缀增量（.resumable）/ 短冷文本或流式 .initial 同步整段 / 冷长文本（含 .initial 非流式）nil→skeletonPlaceholder 三行骨架（任务挂在占位视图自身：`.task(id: text)` 先查缓存回写状态、否则 parseInBackground 同 text 去重、完成后回主线程写 asyncBlocks；占位消失即取消等待，占位重现即重启，短文本/缓存路径不挂任务；P2-2 解析前 12ms 合并等待（仅合并 <12ms 连发 chunk；detached 不可取消，>12ms 间隔仍可能多个过期解析入缓存）+ 前后各查一次缓存；P2-A/B 字节前缀（record.source 非空 + utf8.starts）+ .initial 仅流式同步整段；P2-1 HMMarkdownSettleGate：notifySettledIfNeeded 要求 blocksReady（占位期不回调 onRevealSettled）+ 流式/排水清标记 + (revealID,text) 去重，renderedBlocks 在 revealSnapshot 后补发首拍）；renderedBlocks 里 makePlan(blocks)→units、revealBox.sync 当期同拍、游标前普通 Text/当前 HMStreamRevealText 已揭示前缀/之后不渲染、onRevealSettled/settledEdge/离屏 snap 不变；build 133：仅原子块（!isRevealable：table/code/rule）走 HMBlockArrivalFade + arrivals.arrive，prose/list/quote 直出 itemView（不淡入/不 +2pt 下移、tracker 不记录））+ HMMarkdownListRow/HMMarkdownQuoteView/HMCodeBlockView；build 135：`effectiveReduceMotion = reduceMotion || instant`（直接显示档与 reduceMotion 同一 snap 路径）、`typewriterRate` 注入 `revealBox.sync`、改档立即生效不重置游标/首帧基准 |
| `HMMarkdownParser.swift` | 461 | Markdown 块解析纯函数（461 行；build 130 从 MarkdownView 拆出并改造）：HMMarkdownTaskState/HMMarkdownBlock（Equatable+Sendable）/HMMarkdownParseCheckpoint（lineIndex/utf8Offset/blocks/listIndents/listLevel）/HMMarkdownParseResult/HMMarkdownIncrementalMatch（none/initial/resumable）/HMMarkdownTextPolicy（synchronousColdParseLimit=3_000、parseMode(isCached:incrementalMatch:utf8Count:isStreaming:)：resumable→incremental；initial 仅流式→synchronousFull；短文本→synchronousFull；其余冷长文本→background）；HMMarkdownParser.normalize；parse/parseResult/parseResult(normalized:resuming:) 确定性状态机（检查点只在顶层循环起点且段落已 flush、且 index==0 或 index<行数-1（末行可变不记录）时落；未闭合围栏/表格/引用/段落回退上一安全边界重解析；续解析 = depth 前缀块 + 尾段重解析，与整段 parse 等价）；Foundation-only，可 unhosted XCTest |
| `HMMarkdownBlockCache.swift` | 174 | Markdown 块缓存（174 行；build 136：`fullBlocks(for:storeInFullCache:)`/`incrementalBlocks(for:storeInFullCache:)`/`store(_:for:storeInFullCache:)` 增 `storeInFullCache` 门控——流式中间版本传 false 只写增量环、不写 2MB 全文缓存（防挤兑已落定历史长文本）；`promoteBlocksToFullCache(_:for:)` 落定后补写全文缓存、不动增量环；build 130 从 MarkdownView 拆出并扩展）：HMMarkdownBlockCache（@unchecked Sendable；NSCache 2048 条/2MB 全文缓存 key=源文本，存 blocks+checkpoint；records 环 maxIncrementalRecords=6 存最近「归一化文本+检查点」；incrementalMatch（none/initial/resumable：recentRecord 跳过空 source、按 normalized.utf8.starts(with: record.source.utf8) 精确字节前缀、checkpoint.lineIndex>0 才算 resumable）；canResumeIncrementally = match == .resumable；incrementalBlocks 在前缀记录（含 initial，等于整段）时从检查点续解析；同源去重按字节 elementsEqual；fullBlocks 冷整段；parseInBackground detached 整段解析 + inFlight[text] 同文本去重 + 结果 store 进缓存/环；NSLock 保护环与在途表；init 非 private 供测试隔离实例） |
| `MarkdownTable.swift` | 167 | Markdown 表格渲染（167 行，125 从 MarkdownView 纯移动）：HMMarkdownTableLayout 列宽计算、WidthBox/WidthCache、HMMarkdownTableBlockView VStack/HStack 固定列宽 + 行级 hairline；HMMarkdownStyle 表格令牌 extension |
| `HMStreamReveal.swift` | 916 | 流式揭示纯逻辑+视图（916 行；**build 134 全程匀速，build 135 运行时档位速率**：`baseRate=18` 为默认标准档速率（流式与排水统一按当前 rate）、`maxCharsPerFrame=1`、`maxCarry=0.999`、`maxStep=0.1`、`resumeGap=0.5`、`hardBacklogLimit=20_000`、`hardLag=600`（仅排水阶段起算）；删除 maxRate/maxLag/drainTarget/drainMaxRate/attachThreshold/attachTail 与 backlog/elapsed 追赶加速；build 132 曾调慢 28→18；build 130 未改逻辑）：HMStreamRevealPolicy / HMStreamRevealQueue 全局字符流（units charCount/startOffset；progress hidden/revealing/complete；Anchor 重分类锚定；0 字单元先 hidden 再 complete；build 128 粘性 wasStreaming，流式→收口同批新文本及两拍 sync 仍排水不 snap）/ HMStreamRevealBox（sync/frame/onBoundary/onFinished/settledEdge/noteDisappear/snapAll）/ HMStreamRevealText 已揭示前缀布局（HMStreamRevealPrefix/PrefixCache）；build 133 起 `HMStreamArrivalTracker`/`HMBlockArrivalFade` 仅原子块 code/table/rule 调用（prose/list/quote 直出不淡入不移位）；build 135：`rate` 默认 `baseRate`=18、`rateCeiling`=30、`normalizedRate`/`setRate` 运行时注入、`drainRate = rate`（排水用当前档位速率、改档立即生效）；`maxCharsPerFrame=1`/`maxCarry=0.999`/`hardLag=600` 等 134 语义不变 |
| `HMInAppBrowserView.swift` | 67 | **build 133 新增（并行席位）**：对话链接打开去向纯逻辑 `HMLinkOpenRoute`/`HMLinkOpenPolicy`（仅接管 host 非空的 http/https；按 `LinkOpenMode` 分应用内/默认浏览器；非法丢弃、其它 scheme 交系统）+ `HMLinkBrowserItem` + 原生 `SFSafariViewController` sheet（`HMInAppBrowserView`，Done 经 delegate 清呈现项关闭） |

### 2.2.1 UIKit 时间线容器 / 滚动引擎 / 行视图（build 136 新增，9 个文件）

build 136 把默认时间线从 SwiftUI `ScrollView` + 有界 48 行双向窗口 / 16 行分段 / trim / 向下停稳展开 / 16ms 锚点轮询，改为 **UIKit 非倒置 `UICollectionView`**：全部已加载可见消息进数据源、无逻辑窗口/裁剪；隐藏官方行不进 items。旧窗口代码（`ChatTimelineWindow.swift`/`ChatView+Timeline.swift`/`ChatView+TimelineEvents.swift`/`ChatView+HistoryJump.swift` 与 `ChatTimelineWindowTests.swift`）本批保留为 `-legacyTimeline` 回退，下一批清理。`ChatTimelineRowView.swift` 与 `HMChatRowDisclosureStore.swift` 被 legacy 与新路径共用。

| 文件 | 行数 | 职责 |
|---|---:|---|
| `ChatTimelineRowView.swift` | 608 | **build 136 新增**：行内容抽离（等价移植，legacy/新路径共用）：`HMChatOfficialMessageContext`（`Equatable`）/`HMChatOfficialRunningStatusState`/`HMChatRowIndex`（O(1) 下标视图：`lastUserMessageIndex`/`lastAssistantMessageIndex`/`assistantMessageIndexByTurn`/`lastAssistantReplyIndexByTurn` 查询）/`HMChatRowContextBuilder<Store>`（context 构建复用 `ChatOfficialVisibility` 与 `OfficialProcessPresentation` 策略，等价于旧 `officialContext`）/`HMChatRowActions`/`HMChatRowGap` + `ChatTimelineRowContentView<Store>`（`MessageBubble`/`ConversationRowHost`/`OfficialFlowItemsView`/`ActivityBlock`/`OfficialRunningStatusView`/空态与 older 历史条；不含 `TimelineWindow`/`ScrollViewProxy`）；入参 store/snapshot/settings/disclosure/回调（复制、图片展开、链接、过程展开等） |
| `HMChatRowDisclosureStore.swift` | 196 | **build 136 新增（legacy 与新路径共用）**：行内展开状态外置（`@MainActor ObservableObject`；`HMChatRowDisclosureKey` 稳定 key：process group/reasoning/tool/retry/activity choice/images expanded 等 `binding(for:default:)`）；`revealBox(for:)` 按消息 UUID 缓存 `HMStreamRevealBox` → UIKit cell 回收/复用后同一消息同一状态盒：展开状态不丢、流式逐字进度保留不重播 |
| `ChatView+UIKitTimeline.swift` | 690 | **build 136 新增**：UIKit 时间线接入 `ChatView`：`HMChatTimelineFeature.useUIKitList`（默认 true；`-legacyTimeline` 启动参数或 UserDefaults false 回退）、`HMChatTimelinePlanKey`/`HMChatTimelinePlan<Store>`/`HMChatTimelinePlanCache<Store>`（key 含 snapshot/revision、settings override、`officialTurnChoices`、live flow、activity、running hold、`dayStart`、copied、图片、history flags、`pullArmed`、`processActivityRevision`）、行/条/运行态/空态 token（`HMChatUIKitRowToken`/`HMChatUIKitBarToken`/`HMChatUIKitRunningToken`/`HMChatUIKitEmptyToken`）、`uikitMessagesArea`（`HMChatTimelineRepresentable` + 回底 overlay + 生命周期/键盘/场景/滚动请求/跳转/发送事件 modifiers）；build 137：`isLoadingOlderHistory` 移出 plan key 与 bar token（加载栏自观察 store，预取开始不整表重建）、`HMChatTimelineRepresentable` 显式忽略容器底部安全区（全高延伸到 composer 下方）、`makeUIKitListConfiguration`/`makeUIKitListCallbacks`/`uikitItemContent`（`ChatTimelineRowContentView` + `ChatRemoteOlderHistoryBar`/emptyState/ActivityBlock/OfficialRunningStatusView/底部哨兵）、`sendUIKitCommand`/`handleUIKitJumpTask`/`resolvedUIKitTurnUserAnchor`；`HMUIKitEmptyStateHost`/`HMUIKitBackToBottomBreathing` |
| `HMChatHostingCell.swift` | 105 | **build 136 新增**：轻量 cell（`HMChatHostingCell`：`UIHostingConfiguration` 自撑开、零 margins、复用/高度自报告）；`HMChatRowHeightReporter`（行高回传）、`HMChatCellRootView` |
| `HMChatListViewController.swift` | 598 | **build 136 新增**：非泛型 UIKit 时间线容器（`UICollectionView` + `UICollectionViewCompositionalLayout` list `.estimated` + diffable data source + cell registration）：configuration/contentBuilder 注入（不直接依赖行视图）、diff/reconfigure/reload 与下一 runloop apply、`HMChatRowHeightReporter` 高度缓存、top/bottom inset（键盘/底部遮挡）、短内容 `pinTop`/topInset、idle repaint（仅跳过 presenting sheet 等）、`resetForSessionChange`；build 137：`estimatedRowHeight=120` 与 layout 估算一致、未改动可见行一律复用测量缓存、`syncShortContentTopInset() -> Bool` 仅在 inset 真变时二次 layout；`deferredPrependPending` 在惯性减速中暂挂前插配置（`configurationPrepends` 判定），settle/新拖动/显式命令时强制 flush，暂挂期间不预取 |
| `HMChatListViewController+Anchoring.swift` | 270 | **build 136 新增**：prepend 同一布局事务内锚定：`HMChatPositionAnchor`/`capturePositionAnchor`（header 下约 44pt 阅读行 + fallbacks）、`applyPreservingAnchor`（`CATransaction` 禁动画 + `performWithoutAnimation` + `layoutIfNeeded` + 按内容坐标残差迭代收敛 ≤12 轮）、`HMChatPendingPrependAnchor`/`pendingPrependAnchor` 0.45s 二次稳定、用户接管滚动即解锁、clamp/moveOffset；build 137：prepend 前按 `estimatedPrependShift` 预补偿 `contentOffset`（前插行首次布局即在视口上方，不再创建/测量后被收敛丢弃）、收敛循环跳过已对齐布局、未改动可见行测量复用覆盖无 reconfigure 的 prepend |
| `HMChatListViewController+ScrollEngine.swift` | 438 | **build 136 新增**：`UIScrollViewDelegate` + `HMChatScrollPolicy` 驱动：25pt 底部跟随/pin、回底/`resumeFollowFromButton`、`jumpToItem`（目标尚未 apply 时等待重试 + 精修 offset）、build 137 惯性前插暂挂：`scrollViewWillBeginDragging` / `scrollViewDidEndDecelerating` / `settleUserScroll` / `executeExternalCommand` 强制 flush、`deferredPrependPending` 阻断新预取、自动预取触发/退避（真实上滑武装、2.2 屏、0.35s 节流、空页 1.2s、连续空页/错误暂停）、header reveal 桥接、drag-to-dismiss keyboard、初始贴底收敛（6×40ms）、短内容贴底 |
| `HMChatTimelineListBridge.swift` | 199 | **build 136 新增**：`HMChatListSection`/`HMChatListItem`/`HMChatRowDiffToken`/`HMChatListCommand`/`HMChatListCommandRequest`/`HMChatListCallbacks`/`HMChatListConfiguration` + `HMChatTimelineRepresentable<Store>` 泛型薄壳（`UIViewControllerRepresentable`，`updateUIViewController` 配置转发、`needsReapply` 合并、command 请求投递） |
| `HMChatTimelinePolicy.swift` | 514 | **build 136 新增（Foundation-only，编入 XCTest 闭包 22）**：`HMChatScrollPolicy: Equatable, Sendable` 纯状态机 + 纯几何：`Mode`（following/browsing）、常量 `bottomThreshold=25`/`prefetchLookaheadScreens=2.2`/`prefetchMinInterval=0.35`/`prefetchEmptyBackoff=1.2`/`manualPullThreshold=56`；`Metrics`/`Command`（setFollowing/pinBottom/dismissKeyboard/requestOlderHistory/setPullArmed）/`ItemRole`/`GapItem`；`handleDragBegan`/`handleScrolled(_:pullOverscroll:)`/`handleSettled`/`handleInsetChanged(oldBottom:newBottom:)`/`handleContentApplied(anchorDelta:)`/`resumeFollowFromButton`/`resetForSessionChange`/`notePrefetchStarted`/`notePrefetchCompleted`/`noteUserScrolledUp`/`noteJumpStarted`/`noteJumpEnded`/`noteManualPrefetchRetry`/`noteHistoryReloaded`；静态 `distanceFromBottom`/`bottomOffsetY`/`shortContentTopInset`/`jumpOffsetY`/`topGapForItem`（16/20/24）；build 137 新增 `estimatedRowHeight=120` 与 `estimatedPrependShift(oldIDs:newIDs:anchorID:estimatedRowHeight:)`（锚点前新增 item 数 × 估算行高）；不 import SwiftUI/UIKit、不依赖 `ChatMessage`/`ChatMetrics` |

### 2.3 本机状态层（ConversationStore = ChatStore）

| 文件 | 行数 | 职责 |
|---|---:|---|
| `ChatStore.swift` | 261 | 本机 ConversationStore 主类核心：存储属性/嵌套类型/init/typealias ChatStore |
| `ChatModels.swift` | 531 | 本机领域模型（ChatMessage/ApprovalInfo/Question/Goal/Stats/Session/Workspace/ProviderConfigDraft 等 39 个顶层类型） |
| `ChatStore+Lifecycle.swift` | 409 | 配置/握手/事件通道/工作区 follow/重连/审批应答 |
| `ChatStore+DraftSend.swift` | 257 | 本机发送/忙发/停止：selectModel 生成中允许（仅 guard isReady）；send/sendWhileBusy/cancel 等 121 忙发逻辑未动 |
| `ChatStore+History.swift` | 434 | 本机历史/翻页：loadOlderHistory（去 !isSending，保留 pendingBusySends/busySendInFlight；generation/token/seq 去重）；rebuildMessagesFromHistory 保存并无条件恢复 isSending/turnStartedAt/turnEndedAt/lastTurnFailed；LocalLiveStreamSnapshot 含 wasSending |
| `ChatStore+ProcessTimeline.swift` | 529 | 官方过程时间线（本机历史 + 实时） |
| `ChatStore+ProcessIngest.swift` | 495 | 过程事件摄入/步骤保存/实时 delta 摄入 |
| `ChatStore+Events.swift` | 656 | applyStream/applyEvent/用户消息解析/待发对账/附件加载/文件追踪 |
| `ChatStore+StatsPermission.swift` | 454 | 统计与解析辅助、权限预设、busyEnter、Agent 预设/斜杠命令/目标动作 |
| `ChatStore+Providers.swift` | 438 | 模型供应商凭据/配置 CRUD、模型发现 |
| `ChatStore+WebSearch.swift` | 291 | 网页搜索设置读写/清 Key/测试 Key |
| `ChatStore+Sessions.swift` | 325 | 空白会话复用、会话列表加载、新建/切换/重命名/分叉/归档 |
| `ChatStore+SessionDelete.swift` | 315 | 会话删除插件（trash/purge/永久删除、回执解析） |
| `ChatStore+TrashArchive.swift` | 212 | 回收站/归档列表、恢复、取消归档 |
| `ChatStore+Workspaces.swift` | 191 | 置顶/搜索/团队开关/工作区 CRUD/工作区文件与上下文读取 |
| `ConversationStoreProtocol.swift` | 225 | 会话 store 协议与默认扩展（含 messagesRevision，默认 0；build 136 新增 `processActivityRevision`（默认 0；本机 `historySnapshotVersion`、远程 `activityRevision`），纳入 UIKit plan 缓存 key，避免懒加载步骤/详情只改活动数据时读旧 flow）；build 133 新增排队条契约 `queuedBusyItems`/`busyQueueActionItemID`/`busyQueueActionsAvailable` + `editQueuedBusyItem/removeQueuedBusyItem/steerQueuedBusyItem`（本机/草稿默认空/空闲/不可用/false） |
| `AgentBackend.swift` | 89 | Agent 能力/后端：local/aiHubWritable/aiHubReadOnly 的 capabilities（含 canRespondApproval、supportsBusySend：aiHubWritable=true；build 133 新增 `supportsBusyQueueCancel`/`supportsBusyQueueEdit`：aiHubWritable=true、readonly/local 默认 false）；build 135：`.aiHubWritable.canEditGoal = true`（远程 Goal/Todo 投影与 `/session/goal` pause/resume/edit/clear） |

### 2.4 远程会话状态层（RemoteConversationStore）与远程历史

| 文件 | 行数 | 职责 |
|---|---:|---|
| `RemoteConversationStore.swift` | 320 | 远程会话 store 主类：@Published pendingBusySends/busySendInFlight/busyEnterMode、busySendBaselineSeq/steerInterruptBaselineTurn、setRemoteBusyEnterMode、localSentImagesByClientID 等；build 133 新增 @Published `queuedBusyItems`/`busyQueueActionItemID`/`isQueueFeedReady`、`busyQueueActionToken`/`lastBusyQueueErrorText`；build 135：@Published `goal`/`todos` 与投影状态机 `goalProjection`（持久状态以纯状态机为准再同步 @Published） |
| `RemoteConversationStore+Lifecycle.swift` | 518 | 加载/刷新/权威终态跟踪/运行态对账/诊断环/流控/makeClient/错误降级；build 135：stop/cancel 清 Goal/Todo 实时投影并作废在途目标动作令牌 |
| `RemoteConversationStore+ModelsPermissions.swift` | 411 | 远程模型/权限/团队/预设目录：selectModel、setRemotePermission 去 isSending（保留 busy/gate/sid/回滚/真实错误）；setTeamEnabled 保持 guard !isSending；模型目录/团队/远程权限加载与切换；build 135：权限加载记录投影 seq，stats 基线带 seq（期间 SSE 推进则迟到基线丢弃，不覆盖/不倒退）；Goal 动作见 +Goal |
| `RemoteConversationStore+HistoryTimeline.swift` | 794 | 远程历史→消息映射/合并 + rebuildMessagesSnapshot 唯一出口 + RemoteTimelineRevision 计数（删 pendingBusySends/busyEnterMode 计算 stub，改主类存储属性） |
| `RemoteConversationStore+ProcessTimeline.swift` | 842 | 官方过程时间线（842 行；build 134 拆出 `RemoteConversationStore+ProcessTimelineLive.swift` 314 行，纯移动；远程历史确定性近似 + 实时 SSE 顺序）；build 126：`buildOfficialRemoteHistoryFlow` 用 `flushProcessSteps(before:)` 把未匹配 seq 步骤按 seq 升序插到下一个 item 之前（thin 快照下最终回复后不再残留过程组；seq 匹配到 assistant item 的步骤顺序与旧实现一致，未匹配 seq 的由旧版堆到 flow 尾部改为按 seq 插入，末尾剩余仍按 seq 升序在尾部）；build 128：同一 assistant item 的 seqSteps 与 reply 按 item.blocks 块序交织（think 先出、text→reply；tool-call 先配对：ask_user_question 跳过、callId 非空只按 callId 不兜底、缺 callId 才顺序；未匹配任何 block 的步骤在第一条 text reply 前补出，thin 剥块回到 126 行为），与 live 顺序一致 |
| `RemoteConversationStore+ProcessTimelineLive.swift` | 314 | **build 134 拆出（纯移动）**：远程过程时间线 live SSE 事件应用（`officialLiveApplyToolDelta`/`ApplyTextDelta`/`ApplyToolCall`/`ApplyToolResult`/`ApplyRetry`/`Close`/`CloseStep`；`officialLiveFinishStreamingReasoning` 随行） |
| `RemoteConversationStore+LiveHistoryFlow.swift` | 292 | **build 133 新增，build 135 P2 收尾**：冷启动/中途 attach 运行中轮次的 history+live flow 合并（`officialMergedLiveHistoryFlow`）：历史作底（完整 turnProcess/已完结回复/块序）、live 叠加/最新状态；reply 按 messageID、tool 按 callID/id/seq+index、think 按 id/seq+index/摘要（不按块 index 撞）、retry/notice/context 去重；已完成历史步骤不被 live running 降级；历史缺的 live 条目插到后一个 live 锚点历史位置前/末尾；`isOpen/terminalKind` 取 live、`startedAt` 优先历史、interleaved OR、olderSteps 元数据保留；build 135：live running 守卫（只认同 id 且仍 running/live 的历史 think，历史 think 缺 seq 不吞并已完成旧思考）、合并后 isFinal 归一为最后一条 reply（历史中间回复不强行提升）、live 终态合并收口历史残留 running/unknown（工具→stopped、思考→ok、retry scheduled→cancelled 清 inFlight）、锚点历史下标非单调守卫追加末尾 |
| `RemoteConversationStore+Goal.swift` | 142 | **build 135 新增**：远程 Goal/Todo 投影接线与 `/session/goal` 动作（pauseGoal/resumeGoal/editGoal/clearGoal）；stats 基线带 seq、SSE 整帧应用、切会话/停流/resync 清空；ref 取自最新投影（不乐观改写）、在途令牌防串、成功以服务端回执或下一帧投影为准（期间有新帧则忽略回执）、错误按 error.code 分类（403 降级只读、stale/not-found/transition 刷新投影） |
| `RemoteConversationStore+PermissionRecovery.swift` | 84 | **build 135 新增**：权限加载恢复纯策略 + 诊断（`RemotePermissionRecoveryPolicy`：门控退避 [500,1500,3000]ms、状态恢复/门控解除触发判定、退避调度条件；`loadRemotePermissionWithDiagnostics`/门控跳过记录/重试调度/耗尽诊断，不写正文/凭据） |
| `RemoteConversationStore+ActivityProcess.swift` | 872 | 过程块 enrich/步骤补页/详情懒加载/live-steps/事件解析辅助 |
| `RemoteConversationStore+SendDraft.swift` | 978 | 远程发送草稿：普通 send（mode:nil）与忙时 sendWhileBusy/performBusySend（mode queue|steer；拒绝斜杠；草稿 accepted 后精确消费；上传复用；失败 getDelivery/恢复；acceptBusySend/pending；reconcilePendingBusySendsWithHistory/OnLiveUserMessage(clientMessageId,text,seq)；canSend 无 busySendInFlight guard 拦普通路径）；build 133 acceptBusySend 若同 clientMessageId 队列帧已先到则不再追加本地乐观项 |
| `RemoteConversationStore+SSE.swift` | 932 | 远程 SSE：user/message cid 精确/seq>baseline 文本对账 pending；steer 旧轮迟到 turn/end 保护（currentLiveTurn>endedTurn && endedTurn≤baseline）；live 用户消息/图片注入；build 133 新增 `isQueueFeedReady`（收到权威 session/queue 帧 true；EOF/错误/resync false）+ `case "session/queue"` → `applyBusyQueueFrame`（AIHubQueueRules 解析/对账，仅 queued 上条，命中 clientMessageId 消费本地乐观项；resync 清空队列+作废在途令牌）+ `busyQueueActionsAvailable` + `editQueuedBusyItem/removeQueuedBusyItem/steerQueuedBusyItem`（`performBusyQueueAction` 令牌绑定、accepted 先本地生效、steer 记 `steerInterruptBaselineTurn`、错误分类 `session/queue-item-not-found`/`session/steer-unavailable`/`session/attachment-invalid`/403/404/网络，统一错误横幅）；build 135：`cursorAdvancingSeq`（`session/projection` 顶层 seq 不推进 streamCursor）、`case "session/projection"` 整帧覆盖/seq 单调、resync 清投影并作废目标动作令牌、steer 内联改调 `recordSteerInterruptBaseline()` helper |
| `RemoteConversationStore+Attachments.swift` | 180 | 历史图片加载/缓存、remoteMediaSnapshot、artifact 查询/下载（build 126：historyImages 对 assistant 只用 blockImages + unavailableImages；预取/索引仍走 item.images） |
| `RemoteChatView.swift` | 800 | 远程聊天壳（800 行）：`.sheet(item:$activeSheet)`/ModelPanel sheet 注入 `hmSheetDismissing`；SessionInfoSheet 传 modelPanel（focus 保留）；build 135：onRunningChange 上报真实生成态（首次 load 后上报，离开保留仍在跑的覆盖）、权限重试状态机（门控退避 0.5/1.5/3s、状态恢复/生成结束/打开面板触发、成功后停、真实失败不自动循环）、onPermissionPanelOpened、permission panel isLoading/loadErrorMessage、打开信息卡按需重试 |
| `RemoteChatDraftStore.swift` | 116 | 远程会话内存草稿（App 根持有、按 profile+session 隔离；删档案时 removeProfileDrafts） |
| `RemoteDraftConversationStore.swift` | 800 | 远程新建会话草稿 store（RemoteDraftConversationStore，首发送才 session/new，幂等）+ 欢迎页包装视图（原 RemoteNewSessionDraftView.swift，build 111 后改名） |
| `RemoteHistoryStore.swift` | 677 | 远程只读历史状态（分页/增量/代次校验） |
| `RemoteHistoryModels.swift` | 695 | 远程历史解析与展示模型（RemoteHistoryItem/ToolCall/ModelRef 等） |
| `RemoteHistoryPagingViews.swift` | 207 | 远程更早历史状态条 + 下拉触发器（207 行；build 136：`ChatRemoteOlderHistoryBar` 增 `showsManualLoad: Bool = true`——远程维持 11.5pt 手动按钮，本机自动预取传 false 时显示 `Color.clear` 32pt 透明占位以保持本机旧视觉；build 135 精简）：加载中 36pt 小 spinner（`HMOlderLoadingRow`）、11.5pt 纯文字「加载更早的消息」按钮、28pt armed 小胶囊（下拉提示）、「已经到最早了」轻文字、错误卡+重试保留；只有服务端明确 hasMore==false 才显示到最早，不再有任何阻断式上滑提示 |
| `RemoteAttachmentCache.swift` | 91 | 远程历史图片磁盘缓存（内容寻址、64MB 上限） |
| `RemotePermissionSupport.swift` | 300 | 远程权限桥接（/permission 命令读写当前档位/选项）；build 135：轮询窗口 20×200ms=4s（冷启动/弱网回写慢），首轮立即读取命中即返回，其它逻辑不变 |
| `TurnNavigation.swift` | 644 | 轮次导航 Sheet（HMSheetCloseButton、搜索 17/r10 field、轮次卡 r18、重试 44、字号 14） |

### 2.5 远程连接 / 配对 / 线路 / AI Hub 直连协议

| 文件 | 行数 | 职责 |
|---|---:|---|
| `AIHubDirectClient.swift` | 32 | AI Hub 直连客户端主类核心：baseURL/paired/session/clockOffsetMs/静态常量/init |
| `AIHubDirectModels.swift` | 117 | AI Hub 模型：配对凭据/会话活动/图片附件/上传结果 |
| `AIHubDirectError.swift` | 193 | AI Hub 直连错误类型与分类文案 |
| `AIHubDirectClient+Pairing.swift` | 140 | 一次性票据加密配对（pair） |
| `AIHubDirectClient+Request.swift` | 228 | 普通 v2 E2EE 请求：send/sendOnce/decryptEnvelope |
| `AIHubDirectClient+Read.swift` | 63 | 只读接口：listSessions/listWorkspaces/connection-info/getSession/sessionStats/unarchiveSession |
| `AIHubDirectClient+Write.swift` | 177 | 远程写接口：重命名/分叉/新会话/模型选择/团队/置顶/归档/工作区写 |
| `AIHubDirectClient+Directory.swift` | 190 | 目录浏览/新建工作区 + 会话消息/轮次/步骤/附件读取 |
| `AIHubDirectClient+AgentPresets.swift` | 11 | 远程 Agent 预设目录接口：GET agent-presets（插件 session-presets） |
| `AIHubDirectClient+Messaging.swift` | 329 | M2a 写入：图片/文件分片上传、sendMessage/stop/审批提问作答/delivery/static probeHealth；build 133 新增 `queueUpdate(sessionId:itemId:action:)`（POST `session/queue/update`，edit/remove/steer，空内容/缺参本地拒绝；插件对宿主错误统一 HTTP 400 + `error.code`，403/404/其它 HTTP 透传，错误原样抛 `AIHubDirectError`） |
| `AIHubQueueRules.swift` | 216 | **build 133 新增（Foundation-only，编入 XCTest 闭包）**：`AIHubQueuePlacement`/`AIHubQueuedMessage`（id/正文/placement/clientMessageID/imageCount/hasOtherBlocks；`isQueued`、`canEditText`、`previewText`）＋ `AIHubQueueUpdateAction`（edit/remove/steer 线上 body、`isAllowed`、displayName）＋ `AIHubQueueRules.parseItems`（`session/queue` items → 归一化项；text 块拼接、照片说明行剥离、字符串 content、投递身份 `mobile:` rpcId/显式 clientMessageId）＋ `reconcile`/`localPendingIDsToKeep`（仅 queued 消费本地乐观项、宿主顺序、重复 id 去重、steering 仅回执） |
| `AIHubGoalRules.swift` | 454 | **build 135 新增（Foundation-only，编入 XCTest 闭包）**：远程 Goal/Todo 投影与动作纯规则 —— `AIHubGoalRef`/`AIHubGoalSummary`/`AIHubGoalTodo`/`AIHubGoalAction`（pause/resume/edit/clear，无 complete）/`AIHubGoalActionError`/`AIHubGoalFailureKind`；`parseGoal`/`parseTodos`/`parseActionGoalResponse`/`parseProjectionFrame`/`actionBody`（edit 需非空 objective 去空白、ref CAS）/错误分类（GOAL_STALE_REVISION/GOAL_NOT_FOUND/GOAL_INVALID_TRANSITION/GOAL_AGENT_NOT_LIVE/GOAL_INVALID_OBJECTIVE 等 + 403/404/408/5xx 状态兜底）/动作错误文案与刷新策略/`cursorAdvancingSeq`（session/projection 不推进游标）；`AIHubGoalProjectionState` 纯状态机（stats 基线 seq 守卫、SSE 整帧 null 覆盖、seq 单调、成功响应仅在无新帧时生效、在途动作令牌、切会话/reset） |
| `AIHubDirectClient+Goal.swift` | 23 | **build 135 新增**：`goalAction(sessionId:action:ref:objective:)` → POST `session/goal`（body 由 AIHubGoalRules.actionBody 组装；插件 session-goal.js，input 权限）；错误 400+error.code 原样抛 `AIHubDirectError` |
| `AIHubDirectClient+TransportSupport.swift` | 343 | URL/编码/校验 + 时间/HTTP/JSON/失败解析/错误映射（含 AIHubServerFailure） |
| `AIHubDirectClient+Stream.swift` | 137 | M2a 会话 SSE 实时流（sseHTTPFailure/sseNetworkFailure/prepareSessionStream/sessionStream） |
| `AIHubDirectClient+FileTransfer.swift` | 547 | 产物元数据/文件下载（签名请求、分片、响应头校验、解密）+ 私有 wire 类型 |
| `AIHubCrypto.swift` | 308 | E2EE v2 纯字节原语：HKDF-SHA256/AES-256-GCM/HMAC/签名规范串 |
| `AIHubSessionStream.swift` | 311 | SSE 逐帧客户端（URLSessionDataDelegate、frameSeq、v2 解密、取消清理） |
| `AIHubGzip.swift` | 288 | 纯 Foundation gzip 解压（RFC1952，给 SSE z:"g" 帧） |
| `AIHubPairingInvite.swift` | 263 | 配对邀请解析与地址规范化（dshpair://） |
| `AIHubQRScannerView.swift` | 183 | 配对二维码相机视图（AVFoundation） |
| `AIHubQRScannerScreen.swift` | 90 | AI Hub 配对扫码屏（相机预览 chrome：44pt 玻璃关闭 + 居中标题；错误卡 48 彩色 camera tile；相机逻辑在 AIHubQRScannerView） |
| `AIHubPairingSheet.swift` | 363 | AI Hub 远程配对 Sheet（共享壳：SettingsDetailScaffold + HMSettingsHeroCard 扫码引导 + 多行粘贴 + InfoRow 摘要 + 彩色候选行 + 主按钮；逻辑未改） |
| `RemoteConnectionModels.swift` | 416 | 远程连接领域模型：ConnectionProfile/RemoteConnectionStatus/RemoteSessionRow/WorkspaceGroup/Item/目录/RemoteWriteKey/ActivePrompt |
| `RemoteConnectionState.swift` | 721 | 远程连接状态主类核心：存储属性/嵌套类型/加载/探测（loadToken stale guard）/自动选线/刷新/加载权限等；build 135：`liveRunningSessionIDs`/`setLiveRunning`/`isLiveRunning`（聊天页实时上报，仅值变化发布）、`reconcile`（权威列表校准/清理 stale）、`refreshListQuietly`（根页重新可见时静默重读，不切 connecting/不覆盖错误）；归档瞬时失败保留旧 archivedSessions、不 partial、600ms 静默重取 archived 一次、`retryArchivedList`/`isRetryingArchived`（只重取归档、不动主列表）、permissionDenied 仍明示；清理点（重新配对/凭据失效） |
| `RemoteConnectionState+WriteActions.swift` | 545 | 统一远程写动作：置顶/重命名/分叉/归档/恢复/删除工作区/新建会话等 |
| `RemoteConnectionState+Directory.swift` | 188 | 目录根/列表浏览、新建目录、新建工作区 |
| `ConnectionRegistry.swift` | 175 | 档案注册/状态缓存/线路选择/加载与保存 |
| `RemoteNetworkLinesSheet.swift` | 463 | 远程网络线路 Sheet（463 行）：新参数 `isDismissing=false`；关闭中取消 measureTask/清 isMeasuring、EKG `isScrolling: isScrolling || isDismissing` 暂停、2s 探测由 ContentView 停/onDismiss 恢复；build 135：去掉每行「手动固定」「切换」按钮（整行/单选选择，离线灰显不可选）；右侧只显示延迟或离线状态；✓=用户选择、「使用中」徽标+左竖条=当前实际线路；底部「✓ 为所选线路；「使用中」为当前实际线路。」；自动行原说明保留；a11y 更新 |
| `HMConnectionMonitorCard.swift` | 562 | 远程连接监控 Hero 卡（可复用纯值组件）：EKG TimelineView（30→20fps、滚动 isScrolling 暂停相位冻结/恢复、子采样 6、Canvas 异步、单趟 6 桶、Equatable 手写 ==）+ 状态/地址·线路/重新测速钮 |
| `RemoteNetworkLines.swift` | 169 | 线路选择模型/探测状态/连接信息解析 |

### 2.6 设置 / 模型 / 供应商 / 权限

| 文件 | 行数 | 职责 |
|---|---:|---|
| `SettingsView.swift` | 212 | 设置中心（Large Title + 分组卡 + 彩色 hub 行；发送行为 hub value = sendingBehaviorSummary：统一本机引擎值 / 分开「本机 X · 远程 Y」） |
| `SettingsDetailPages.swift` | 845 | 设置二级页（845 行，build 133 含并行席位链接打开方式行）：会话显示页行顺序 作用域 → 显示工作过程 → 工作步骤展示 → **工作步骤收起时机**（回答结束后/下次有新消息时，subtitle 选择何时自动收起工作步骤，统一/分开绑定）→ 收起后显示的回复（仅 mode != verbose 显示，官方）→ 性能与用量（官方组名「性能与用量」+「选择性能与用量信息展示的详细程度」）→ **网页链接**（新分组「网页链接」一行「网页链接默认打开方式」/副文官方「对话中网页链接的打开位置」，分段 应用内侧边栏(默认)/默认浏览器；`AppSettings.linkOpenMode` 持久化 `harness-mobile.settings.link-open-mode.v1`，本机/远程共用）；工作步骤展示 subtitle 官方「选择希望看到多少工具调用细节」+ 四档语义；SettingsSendingPage 发送行为作用域不变；build 135：网页链接之后新增“回复显示”分组 →「打字机速度」行（副文「对话流式回复的逐字显示速度」，四档 慢/标准/快/直接显示，footer：仅影响流式回复的逐字显示；开启“减弱动态效果”时始终直接显示；修改立即生效；本机与远程共用，不修改电脑端 DSH 设置） |
| `SettingsComponents.swift` | 179 | 设置小组件：HMIconPalette（12 彩色 token + provider FNV 取色 + 深灰 fallback）/ HMSettingsIconTile（30·34·48 三档）/ HMSettingGlyph / HMSettingsGroup（header 15 medium/footer 14 secondary）/ HMSettingControlBlock（17/14）/ HMSettingsTokens |
| `SettingsUIKit.swift` | 500 | 共享设置组件：HubRow/OptionRow/ToggleRow（原生带 label Toggle）/InfoRow（valueLineLimit 预留）/StatusNotice（HMNotice onClose）/HeroCard 等 |
| `SettingsNotificationsPage.swift` | 200 | 设置→通知页 |
| `SettingsTeaRoomPage.swift` | 259 | 茶话间（局域网 FileBrowser）设置 |
| `AppSettings.swift` | 770 | App 设置模型与持久化（770 行，build 133 含并行席位链接打开方式设置）：build 127 新增 `collapseTiming`（默认 completion；unified + local/remote override，keys collapse-timing[-local|-remote].v1）+ `collapseTiming(for:)`/`setCollapseTiming`/`presentationPolicy(for:)`；新装默认官方 workStepsMode=detailed / foldedReplies=all / collapseTiming=completion（有旧三档键仍走 migrate）；build 133 新增 `linkOpenMode`（`LinkOpenMode` inAppSidebar 默认 / defaultBrowser，key `harness-mobile.settings.link-open-mode.v1`，全局共用）；build 135 新增 `typewriterSpeed`（`TypewriterSpeed`，默认 standard=18，key `harness-mobile.settings.typewriter-speed.v1`，缺失/非法回退标准、不改写 UserDefaults；本机/远程共用）；其余外观/字号/过程显示/图片质量/runningGlyph/发送行为作用域不变 |
| `TypewriterSpeed.swift` | 69 | **build 135 新增（Foundation-only，编入 XCTest 闭包）**：打字机速度四档（slow 12 / standard 18 默认 / fast 26 / instant 直接显示；`rate` instant 为 nil；`revealRate` 回退标准；title/detail；`defaultsKey = "harness-mobile.settings.typewriter-speed.v1"`；`resolved(rawValue:)` 缺失/非法回退 standard） |
| `ProvidersView.swift` | 300 | 供应商列表（单层 NavigationStack、行级隐藏分隔线、删除结果顶部常驻 HMNotice success 4s、44 玻璃加号、去重复计数；官方卡 + 自定义卡） |
| `OfficialDeepSeekEditorView.swift` | 144 | 官方 DeepSeek API Key 编辑页（共享壳 + 品牌蓝 34 tile + 共享 Secure/TextField 眼睛切换） |
| `ProviderEditorView.swift` | 385 | 供应商编辑页（SettingsDetailScaffold + HMSettingsGroup/ControlBlock/共享输入/Toggle/InfoRow/彩色 tile；获模型/编辑模型 sheet；垃圾桶删除模型） |
| `FetchModelsView.swift` | 261 | 获取并勾选模型页（候选选择） |
| `ModelConfigView.swift` | 373 | 单个模型设置页（共享壳：容量/输入能力/推理等级 Toggle + 原 Picker + API 值；保存/校验逻辑未改） |
| `ModelProviderSupport.swift` | 281 | 容量解析/推理等级草稿/发现模型/Provider schema 支持 |
| `ModelPanelView.swift` | 357 | 模型与推理面板 Sheet（357 行）：模型行/列表/推理档位生成中可切换；团队 Toggle 生成中禁用；读 `\.hmSheetDismissing` 关闭中 guard contentHeight 回写 |
| `PermissionPickerView.swift` | 235 | 权限选择 Sheet（235 行）：读 `\.hmSheetDismissing` 关闭中 guard 动态 detent 回写（打开时不变）；build 135 空态：远程加载中显示「正在读取远程权限…」、有真实失败/门控原因显示「暂未获取到权限选项：<真实原因>」、都无则中性说明（不再「请确认引擎已就绪」死文本）；沿用既有行胶囊样式/槽位 |
| `HMPresetDisplay.swift` | 36 | 预设中文名/说明显示（`HMPresetModeSheet` 已删；批 5 统一走 `HMPresetPicker`） |
| `HMPresetPicker.swift` | 158 | 双端统一模式/预设选择 sheet（原生表面 + inline 标题 + leading HMSheetCloseButton；30/15/r8 彩色 tile、行 56、`.hub` 56 分隔、16.5 medium/14 regular、唯一 ✓ + broken HMBadge；诚实加载/错误/空态） |
| `ExtensionsView.swift` | 93 | 扩展 Tab 入口：HMSettingsHeroCard 彩色 48 tile + 真实状态指标（搜索引擎 / 自建引擎 / 网页抓取） |
| `HMRunningGlyph.swift` | 255 | 运行中图案模型与存储（whale/symbol/custom、UserDefaults 键、Application Support 文件、ImageIO 降采样 ≤256 + 剪影、原子写、回退） |
| `HMRunningGlyphView.swift` | 70 | 运行中图案视图（静态官方鲸鱼 / SF Symbol + pulse / 自定义剪影，统一 tint、reduceMotion） |
| `SettingsRunningGlyphPage.swift` | 254 | 设置→外观与阅读→运行中图案：预览 / 内置 5 SF Symbol / PhotosPicker 自定义剪影 / 恢复官方鱼尾（按钮文字 17 medium） |

### 2.7 会话管理 / 侧栏 / 标签 / 通知

| 文件 | 行数 | 职责 |
|---|---:|---|
| `LocalSidebarPage.swift` | 859 | 本机侧栏（50pt 对齐、置顶组头统一；build 132 SidebarListSnapshot 快照，过滤/分组/排序/搜索各一次；删除/新建提示条改用共享 HMNotice(onClose:)（warning/success/图标保留）；搜索/标签/归档/置顶/折叠/新建逻辑） |
| `SessionManagementView.swift` | 803 | 回收站/归档管理内容（设置二级页嵌入 SessionManagementContent）；含清理确认 |
| `SessionDeleteConfirmSheet.swift` | 135 | 彻底删除二次确认面板 |
| `SessionInfoSheet.swift` | 878 | 会话信息 Sheet（878 行）：3 tile 网格 + 真实行 + modelPanel 子 sheet（立即弹出/关闭回信息页/旧 follow-up 兜底）；`@Environment(\.hmSheetDismissing)` 关闭中冻结 contentHeight 回写、30fps 运行中环 paused；权限子 sheet 注入 env |
| `SessionMediaSheet.swift` | 722 | 会话媒体/文件/链接 Sheet |
| `SessionTagEditorSheet.swift` | 160 | 会话标签编辑 Sheet（HMSheetCloseButton + HMSettingsTextField + 保存；容器 16/12/24/16） |
| `SessionLocalMetadata.swift` | 111 | 本机会话元数据（标签/置顶工作区项目，按作用域隔离） |
| `SessionSearchRules.swift` | 105 | 本地元数据作用域/标签/搜索查询规则 |
| `TaskNotifications.swift` | 641 | 任务通知偏好/目标/协调（分类、覆盖、通知发送） |
| `TaskNotificationSettingsSheet.swift` | 170 | 任务提醒设置 Sheet（HMSheetCloseButton + 彩色 30 tile 目标头 + 提醒恢复；保存逻辑未改） |
| `SessionDrawer/HMDrawerModel.swift` | 69 | 抽屉数据模型/行/后端标识 |
| `SessionDrawer/HMDrawerContextMenu.swift` | 154 | 抽屉动作定义/菜单/本机动作协调器 |
| `SessionDrawer/HMDrawerRowView.swift` | 213 | 会话行（纯文字 16.5；当前 accentSoft r10 底 + 3pt accent 左竖条；运行环/未读/删除进度/长按菜单保留） |

### 2.8 图片 / 附件 / 预览 / 工作台 / 搜索设置

| 文件 | 行数 | 职责 |
|---|---:|---|
| `ImageAttachment.swift` | 88 | 图片预处理（档位压缩/JPEG）与缩略图 |
| `ImagePreviewView.swift` | 747 | 图片预览/图库（关闭钮 44 圆玻璃；4 处反馈动画 reduceMotion；手势/翻页/保存/分享/黑底隐藏/VoiceOver 强制 chrome） |
| `CameraPicker.swift` | 92 | 相机拍照封装（只拍照） |
| `HMDocumentPicker.swift` | 82 | 系统文件选择器封装（asCopy） |
| `RecentScreenshotCoordinator.swift` | 152 | 最新系统截屏候选（本地缩略图，点击才读原图） |
| `ArtifactFiles.swift` | 743 | 产物文件卡：本机 QuickLook/分享 + 远程按需查询/分片下载/校验 |
| `WebSearchSettingsView.swift` | 657 | 网页搜索与获取设置页（共享壳；字号整体升到 15/14/16.5，信息文字 secondary；优先级/自建配置/测试/Key 管理逻辑未改） |
| `WebSearchEngineSpecs.swift` | 61 | 五个内置搜索引擎规格 |
| `WorkbenchView.swift` | 365 | 工作台（文件/上下文两 tab；未接入「改动」tab 已隐藏） |

### 2.9 引擎宿主 / 官方 API 适配 / 诊断

| 文件 | 行数 | 职责 |
|---|---:|---|
| `NodeHost.swift` | 149 | 内嵌 Node 引擎宿主：启动/监听恢复 marker；build 132 轮询读盘+JSONDecoder 移入 detached（Sendable HostRecord），await 后复查 .failed，300ms/90s 语义不变 |
| `WebEngine.swift` | 424 | 官方 API 适配：WebEngineClient/ChatTransport/WebEngineStreamMux/WebEngineError；build 132 JSON 编解码/请求体组装/回复解析移入 nonisolated static + Task.detached（一次性转移盒 WebEngineJSONTransferBox，WebEngineError: Sendable） |

### 2.10 测试文件（`HarnessMobileTests/`：测试目标，unhosted，不打包进 app）

`HarnessMobileTests` 为 unhosted `bundle.unit-test`（build 111 工作树候选，task-51）：被测纯逻辑 Swift 直接编入测试 bundle，不依赖 app target、不链接 NodeMobile、不启动 app / NodeHost，**不打包进 app**。CI 独立 `test` job 执行 `xcodebuild test -scheme HarnessMobileTests`；计划与源文件闭包清单见 [`docs/xctest-plan.md`](xctest-plan.md)。以下为 `HarnessMobileTests/` 下 **17** 个测试 Swift（不计入上面 App 的 191 个；共 **331** 用例）：

| 文件（仓库根相对路径） | 行数 | 职责 / 覆盖点 |
|---|---:|---|
| `HarnessMobileTests/AIHubCryptoTests.swift` | 214 | E2EE v2 原语：hex/base64 严格编解码、HKDF、AES-256-GCM、规范串/HMAC、upBody/AAD（19 用例） |
| `HarnessMobileTests/AIHubPairingInviteTests.swift` | 208 | 配对地址规范化与 hostPort、dshpair:// / 候选解析优先级、错误分类（17 用例） |
| `HarnessMobileTests/AIHubQueueRulesTests.swift` | 236 | **build 133 新增**：`session/queue` items 解析（queued/steering、source.rpcId `mobile:` 前缀/显式 clientMessageId、多 text 块/字符串/图片/其他块/照片说明哨兵、坏行跳过）、`normalizedClientMessageID`、`reconcile`（仅 queued 进条并消费本地乐观项；steering 仅回执；保序/重复 id 去重/空帧不消费）、`queue/update` 动作体（edit/remove/steer）、`isAllowed` 矩阵、`AIHubQueuedMessage` 相等性（14 用例） |
| `HarnessMobileTests/HMSessionDeepLinkTests.swift` | 176 | **build 134 新增**：深链解析/生成 23 用例（合法/percent-encoded/空白 trim/大小写/缺失/空/其它 scheme·host/子路径/query 名大小写/`+` 字面量/额外 query/fragment/first-wins/makeURL 编码与 roundtrip/常量契约） |
| `HarnessMobileTests/ChatTimelineWindowTests.swift` | 257 | 时间线有界窗口状态机 back/range/hold/focus/expand/trim 48 行上限（22 用例）；**legacy 暂留（build 136：默认路径已不用该窗口，仅 `-legacyTimeline` 回退；测试仍随测试 target 编译通过，下一批随 legacy 清理重写/移除）** |
| `HarnessMobileTests/HMChatTimelinePolicyTests.swift` | 863 | **build 136 新增（47 用例）；build 137 49 用例**：`HMChatScrollPolicy` 纯状态机与几何——默认值/阈值（25/2.2/0.35/1.2/56）；dragBegan 立即 browsing 并清错误暂停/空页连击；真实上滑出 25pt 才 exit-follow 并武装、阈值内/程序化滚动不离开；browsing 向下滚到底/停稳在底恢复 following 与 pin、高于阈值保持 browsing；isJumping 不翻转；inset 变化/contentApplied（following→pin、browsing 由容器锚定）；停稳在顶可触发预取（无手势）；跟随/未武装/预取开关/边界/insetTop；0.35s 节流、空页 1.2s 退避、连续 2 空页暂停、新拖动清暂停、成功页复位、错误停自动、hasMore=false 停；56pt 下拉武装/不回跟随/松手复位/合成回调保持/成功保留到松手；回底按钮恢复；resetForSessionChange 清全部（含 reachedOldest）；手动重试/历史刷新清理；跳转 helper 与 `distanceFromBottom`/`bottomOffsetY`/`shortContentTopInset`/`jumpOffsetY`/`topGapForItem`（16/20/24、首末/越界/空/nil）；build 137 新增 `estimatedPrependShift`（仅计锚点前新增项、旧项不重复、锚点缺失/nil/首位/空表/新 chrome 行/自定义行高/默认 120） |
| `HarnessMobileTests/ModelProviderSupportTests.swift` | 191 | 容量解析、推理档位排序/规范化、Gemini 协议收窄与 reasoningError 分支（15 用例） |
| `HarnessMobileTests/RemoteHistoryModelsTests.swift` | 284 | 远程历史行/页解析、merge 终态不回退、toolPatches 与 metadataRowIDs（26 用例） |
| `HarnessMobileTests/RemoteNetworkLinesTests.swift` | 145 | 线路语义/探测文案、URL 规范化、候选去重与 candidateLines 回退规则（12 用例） |
| `HarnessMobileTests/SessionSearchRulesTests.swift` | 113 | 会话元数据作用域/置顶、标签规范化去重、`#tag` AND 搜索四字段（16 用例） |
| `HarnessMobileTests/WebSearchEngineSpecsTests.swift` | 60 | 五搜索引擎目录/默认顺序、normalizedOrder 幂等补缺与文案规格（8 用例） |
| `HarnessMobileTests/HMStreamRevealPolicyTests.swift` | 665 | **build 134 由 HMStreamRevealTests 拆出；build 135 扩展**（28 用例）：常量（base 18 匀速、maxCharsPerFrame 1、maxCarry .999、maxStep .1、resumeGap .5、hardBacklog 20k、hardLag 600）/首帧基准与首次观察从 0/历史·reduceMotion·换消息 snap/restart/匀速逐帧每帧 ≤1（含 100cps×5s、100cps×130s 长流 revealed 2339 后排水 17767 帧 ≈592s 不提前 snap）/排水 drainRate==base/零积压 idle/极端 25k·hardLag 600s/snap 不重播/8.3fps 低帧率每帧 1 字/resume 首帧基准；build 135 新增：慢/标准/快档运行时速率节奏与每帧 ≤1、标准档等同旧默认、快档低帧率仍 ≤1、排水使用所选档位速率、运行中改档不跳变 |
| `HarnessMobileTests/HMStreamRevealQueueTests.swift` | 578 | **build 134 由 HMStreamRevealTests 拆出**（20 用例）：多 prose/列表逐行/引用顺序、原子块轮到才出、新块到达保留进度、跨块排水每帧 ≤1、全局 backlog、0 字单元、重分类锚定（保留/回落/中段/缩短）、snap 各态、短单段、两拍 sync 粘性 wasStreaming 仍排水不 snap、box settledEdge/noteDisappear |
| `HarnessMobileTests/HMStreamRevealBoxTests.swift` | 315 | **build 134 由 HMStreamRevealTests 拆出；build 135 扩展**（10 用例）：HMStreamRevealBox 生命周期/首帧/新目标 restart/排水完成/snapAll settledEdge/body snap（reduceMotion/非尾条）settledEdge/noteDisappear 仅 snap 当前单元；build 135：box sync 运行时 rate 默认 standard、旧单目标 API 默认 rate、直接显示档走 reduceMotion snap 不逐字；Prefix/PrefixCache 边界与 grapheme 切片/文本变化重建/空文本 |
| `HarnessMobileTests/HMMarkdownParseTests.swift` | 519 | Markdown 解析/增量（519 行；build 130 新增，build 136 扩到 **21 用例**：`HMMarkdownParseTests` 10 + `HMMarkdownBlockCacheTests` 11）：归一化 CRLF/CR；块解析回归（标题/引用/围栏状态/规则/嵌套列表/有序/任务/续行/表格与转义/缺列补空/非标题）；检查点边界（末行可变不记录、空行保留 listIndents/listLevel、未闭合围栏/表格回退构造起点、已闭合围栏后的空行、EOF 截断引用续上合并）；语料 × 每个前缀切分续解析 == 整段（并再续等价）；逐字符流式追加链 == 整段；parseMode 策略（cached/incremental/synchronousFull/background 与上限 3,000 字节）；HMMarkdownBlockCache 全文命中、增量需前缀前驱、追加等价、替换回退整段、逐字符追加链、环淘汰（maxIncrementalRecords）、后台解析入缓存并可续解析；**build 136 新增 2 例**：`testStreamingIntermediateVersionsDoNotEvictHistoricalFullCache`（100 个递增流式中间版本 `storeInFullCache:false` 只进增量环、不写全文缓存 → 不挤掉已落定历史长文本；收口版本仍写全文缓存）、`testStreamingFullBlocksStoreFlagAndPromote`（`fullBlocks`/`incrementalBlocks` 的 flag 语义 + `promoteBlocksToFullCache` 落定补写） |
| `HarnessMobileTests/AIHubGoalRulesTests.swift` | 408 | **build 135 新增**（26 用例）：parseGoal 嵌套/扁平/complete/缺字段；parseTodos 过滤非法项与 null；parseActionGoalResponse 归一 GoalView/clear/complete；parseProjectionFrame 保留 seq+whole values、拒绝畸形/负 seq；状态机：SSE 整帧覆盖+null 覆盖、旧 seq 丢弃/等 seq 幂等、它会话/畸形忽略、切会话清旧投影并报告清除、stats 基线仅在无更新帧时应用（请求期间 SSE 推进则丢弃、seq 未变后应用）、动作响应仅无新帧时生效（期间投影帧则忽略）、clear 置 nil 与在途令牌守卫；actionBody pause/resume/clear 与 edit trim、非法输入拒绝；失败分类按 error.code/状态兜底/Error 值；错误文案与刷新策略；cursorAdvancingSeq 排除 session/projection |
| `HarnessMobileTests/TypewriterSpeedTests.swift` | 119 | **build 135 新增**（5 用例）：默认 standard 与四档 picker 顺序；档位速率映射（12/18/26/instant nil）；速率单调且满足 30fps 每帧 ≤1 字；每档经 defaultsKey 持久化/恢复；缺失或非法存储值回退 standard |

## 3. 命名与维护约定

- `Type.swift`：一个主类型（struct / class / enum / View）；`Type+职责.swift`：同类型 extension（按职责拆，原大文件纯移动而来）；`XxxView.swift`：拆出来的独立视图/表单。
- 每个文件头一行职责注释（**纯移动拆分的 `Type+Area.swift` 按仓库既有先例不加头注释、首行 `import`**：`verify_pure_move.py` 多重集校验会计入注释行，新增头注释会被判「多出 1 条」；职责由本表登记）；新增、改名、拆分或删除文件时，**在同一批里同步更新本表和 README 目录段**。
- 目标：单文件 <1,200 行（硬上限）；超过就按职责再拆，不要回填成大文件。
- 三层模型映射（`ChatMessage` / `RemoteHistoryItem` / `ConversationRow`）尚未收敛；本机/远程各有一套状态机，修改时两边都要看。

## 4. 非 Swift 关键文件

| 路径 | 职责 |
|---|---|
| `tools/dev_checks/check.py` | 本地静态审查（build 136 工作树 **208 Swift PASS** = 191 App + 17 Test）：括号平衡、import 语法+白名单、顶层类型重名、跨文件 private/fileprivate 引用（任意修饰符顺序、插值/Self./self?.）、private(set) 跨文件写、private 类型暴露（顶层+嵌套、多行签名）等 |
| `tools/dev_checks/verify_pure_move.py` | 纯移动拆分等价校验：多重集 + 文件内子序列顺序 + import 合法/覆盖基线模块 + extension 所属类型；`--base --original --result`；**build 134**：基线里已有 extension 头的 owner 同样视为合法 owner（支持纯 extension 文件拆分；多重集/顺序/import 校验不变） |
| `tools/bark-bridge/` | **build 134 新增**：Bark 通知本机桥（`bark-bridge.mjs` 523 / `test-bridge.mjs` 713（25 用例；默认端口被常驻桥占用时 24 passed + 1 skipped）/ `README.md` 146）——127.0.0.1:18765 收插件 `POST /p/2eca…/push/send`（Bearer sendKey 常量时间校验）→ 转 Bark `api.day.app/push`（group Harness Mobile、url=`harnessmobile://session?id=…`、**默认不因 `excludeDeviceIds` 跳过**（可选 `skipWhenOnline=true` 才跳过；避免挂起/锁屏/非当前会话漏通知）、60s 事件去重、Bark 失败 502 让插件重试/入发件箱）；配置 `~/.dsh/bark-bridge.json`（不入库）+ relay pushUrl/pushSendKey + Startup VBS |
| `HarnessMobile/DevChecks/official_process_replay.py` | 官方过程/折叠规则回放检查（纯逻辑，不编译 Swift；1529 行，**135 checks**；build 135：新增 18 场景（think 同 id running 守卫、isFinal 归一/最后 reply、live 终态收口历史 running/unknown、锚点非单调追加末尾等）+ 7 源码不变量（steer 走 recordSteerInterruptBaseline helper）；含 build 133 冷启动 attach 历史+live 合并（9 场景镜像：完整 turnProcess/reply 保留、状态不降级、同 id 不降级、同摘要 running 不吞并、锚点插入、多步同 index think、同摘要一对一、多块 reply 去重、retry；7 组源码不变量）+ build 126 步骤 seq flush 顺序镜像 + build 127 四档策略矩阵/stepRunsGrouped（detailed+next-input+defer）/liveProcessDetail 标题/ReasoningRow 预览镜像与源码不变量 + build 128 blocks 块序交织（无特判）/thin 剥块前置回复前/ask_user_question 不抢 step/callId 非空不兜底/分割线规则/live interleaved 用户锚点/同帧贴底源码不变量） |
| `HarnessMobile/DevChecks/remote_terminal_replay.py` | 远程终端/失败映射回放检查 |
| `HarnessMobile/DevChecks/timeline_window_replay.py` | 时间线有界窗口/跳转重试/闸门/锚点残差/冷启动 reveal/空白与 minHeight 对齐/键盘收起/拖动收键盘/视口变高 idle 回放；1050 行，**22 PASS**（build 135：重写 11–14 为连续上滑新语义 + 新增 20–24 场景与源码不变量：真实拖动武装/松手惯性保持/停稳解除/160ms 冷却连续 fire/自动续页+自动展开到 ids[0]/无阻断提示） |
| `HarnessMobile/DevChecks/markdown_table_replay.py` | 1020 行，Markdown 表格列宽/行高/重叠回放（11 项 + 源码不变量；旧 Grid 模型叠印对照、确定性列宽/行高、cache、行级 hairline）+ build 130 块解析/增量镜像（checkpoint 边界、语料 901 个前缀切分 + 122 步逐字符追加等价、parseMode 决策）+ 源码不变量（HMMarkdownParser/HMMarkdownBlockCache/MarkdownView 接入与行数上限）；复核 P2 镜像（NFC/NFD 字节前缀、空记录、初始检查点、parseMode 新签名）；共 16 组 PASS |
| `HarnessMobile/DevChecks/official_visibility_replay.py` | 助手可见性/折叠/渲染范围/锚点回放（94 checks；fallback、footer 优先、interleaved turn、隐藏行行距归零、render/window 尾分离、build 126 纯过程助手行 hidden 矩阵 + 历史末尾纯工具行不被误判流式（sourceSeq 守卫）+ blockImages 源码不变量） |
| `HarnessMobile/DevChecks/stream_reveal_replay.py` | 跨块揭示/全局字符流/游标重分类/0 字单元/排水/settled footer 源码不变量回放（**1468 行，22 组 PASS**：**build 136 新增 2 组**——12) 非揭示/已落定快速路径（`usesSettledFastPath`/`settledRenderedBlocks` 不 `makePlan`/不构造揭示单元/不 `revealBox.sync`；`RenderCache` 渲染项与 prose 组合文本缓存；`storeInFullCache` 门控 + 落定补写；`ChatTimelineRenderSnapshot` O(1) 索引；`HMMarkdownParseTests` 21 例）与 13) revealBox 外部注入（`HMMarkdownText` `@State revealBox` 初值取注入盒、nil 才内部创建一次；`HMRevealBox` 别名仅透传；行视图按消息 id 从 `HMChatRowDisclosureStore` 取盒）；build 135 打字机档位（4 档 12/18/26/instant → AppSettings 持久化 → HMMarkdownText rate/effectiveReduceMotion 注入 → 设置行位于网页链接之后）源码不变量与镜像；build 134 全程匀速专项（固定 base 18、无追赶/无排水加速、每帧 ≤1 字、hardLag 600、旧常量/追赶公式不得残留、`maxCharsPerFrame`/`maxCarry`/`drainRate = rate`、三测试文件分布 [28,20,10] 源码不变量 + 镜像）；build 133 原子块-only arrival fade 源码不变量（prose/list/quote 直出不调 arrive/不套淡入）；build 130 parseMode/resolveBlocks/reveal sync；HMStreamRevealQueue/Box、MarkdownView、HMStreamReveal、MessageBubble footer 占高门控） |
| `HarnessMobile/DevChecks/queue_actions_replay.py` | **build 133 新增**：505 行，远程排队条纯逻辑镜像 + 接线源码不变量（90 checks）：`session/queue` items 解析（queued/steering/source.rpcId `mobile:`/显式 clientMessageId/多 text 块/字符串/图片/其他块/照片说明行/坏行跳过）、clientMessageId 归一化、reconcile（仅 queued 消费本地乐观项、steering 不进条、保序/重复 id 去重/空帧）、edit/remove/steer 动作体与 allowed 矩阵、malformed 非对象块跳过、P2 源码不变量（5xx/408 结果未确认、stop/cancel 清队列、if-let steer 基线、编辑时禁用他行编辑）；Swift 源码断言 `AIHubDirectClient.queueUpdate` 路径/字段、SSE `case "session/queue"`/对账/`isQueueFeedReady`/resync 清空/错误码/steer 旧轮保护、能力位与协议默认、`showsPendingBusyStrip` 门控、`HMBusyQueueStrip` 编辑/操作/进度/无 isRemote 分叉、行数上限、当前 build 与文档版本一致性（断言已随 build 136 同步为 136 / v1.14 / 17 文件 329 用例 / 191 App 口径并经本地 90 checks 全过） |
| `HarnessMobile/DevChecks/goal_projection_replay.py` | **build 135 新增**：841 行，136 checks —— Goal/Todo 投影纯逻辑镜像（parseGoal/parseTodos/parseProjectionFrame/actionBody/错误分类/状态机 seq 与基线先后/动作令牌 等）+ 契约与接线源码不变量（`/session/goal` 无 complete、ref CAS、cursorAdvancingSeq 排除 session/projection、SSE 整帧、resync 清、canEditGoal、UI 槽位复用）；插件契约只读校验 |
| `HarnessMobile/DevChecks/permission_recovery_replay.py` | **build 135 新增**：651 行，91 checks —— 权限冷启动恢复策略（退避 0.5/1.5/3s、触发判定、成功后停、真实失败不自动循环、门控跳过诊断）+ RemoteChatView/PermissionPicker/ChatView 接线与文案源码不变量 |
| `HarnessMobile/DevChecks/session_running_sync_replay.py` | **build 135 新增**：395 行，67 checks —— 根页运行环 live 同步（快照 running || live、setLiveRunning 仅值变化、reconcile 清理 stale、离开保留、归档运行判定同口径、清理点）+ 接线源码不变量 |
| `HarnessMobile/DevChecks/archived_list_resilience_replay.py` | **build 135 新增**：515 行，75 checks —— 归档列表韧性（瞬时失败保留旧数据、不 partial、600ms 静默重取 archived 一次、retryArchivedList/isRetryingArchived、permissionDenied 明示、主列表无全宽警告、仅归档无数据原因+重试）+ 接线源码不变量 |
| `HarnessMobile/DevChecks/perf_drawer_sheet_replay.py` | **build 135 新增**：706 行，130 assertions —— 抽屉滚动闸门/宿主 Equatable 盒/手势收进子视图、Sheet 关闭帧零 @State/引用旗标、新建工作区在途回写短路 + 源码不变量 |
| `nodejs-project/main.mjs` | 内嵌 Node 引擎入口：runCli(`--profile web`) + patches 注册 + 旧 agent2api 清理 |
| `nodejs-project/container-path-repair.mjs` | 启动前旧 iOS 容器路径自愈：当前容器（含暂时不存在的目录）与非 Data 容器路径（App Group/外部目录）保留；仅旧容器 UUID 记录重映射/丢弃，旧容器 projcache 与 session 项目目录移入 quarantine（fail-soft、幂等） |
| `nodejs-project/tests/container-path-repair.test.mjs` | 上述自愈的离线回归（10 用例；`node tests/container-path-repair.test.mjs` 直跑） |
| `nodejs-project/package.json` | 内嵌引擎依赖（官方 DSH 0.3.0-rc.4、dsh-web-search-free、自研 patches 等） |
| `nodejs-project/patches/web-ios.yml` | 官方 web profile overlay（chat 默认、tool-web、listener-recovery、session-delete、自研 bash/sandbox） |
| `nodejs-project/patches/ensure-web-search-free-profile-patch.mjs` | 幂等写 profile 的 web-search-free 插件补丁 |
| `nodejs-project/patches/attachment-local-ios.mjs` / `intl-segmenter-ios.mjs` | iOS 附件本地化、Intl.Segmenter 兼容补丁 |
| `nodejs-project/patches/plugins/ios-runtime/shell.mjs` | 自研 bash 执行/沙箱 |
| `…/ios-runtime/network-policy.mjs` | 默认拒绝网络的网络策略 |
| `…/ios-runtime/curl-tools.mjs` | 只读 curl 工具 |
| `…/ios-runtime/tea-room-tools.mjs` | 茶话间 FileBrowser 工具 |
| `…/ios-runtime/git-tools.mjs` | 离线 git 工具 |
| `…/ios-runtime/sqlite-tools.mjs` | sqlite3 工具 |
| `…/ios-runtime/rg-tools.mjs` | ripgrep 工具 |
| `…/ios-runtime/official.mjs` | iOS runtime 插件装配入口 |
| `…/ios-runtime/node-cli.mjs`、`node-worker-harness.mjs`（未提交 WIP，永不推送） | ESM 模拟器实验文件 |
| `nodejs-project/tests/aihub-remote-contract.md` 等 | 远程协议/搜索插件契约与测试说明 |
| `docs/ui-baseline.md` | UI Baseline v1（build 35/36 历史冻结稿，非当前事实） |
| `docs/aihub-direct-architecture.md` | AI Hub 直连 + 统一聊天架构设计稿（2026-12-25 v1 历史资料） |
| `docs/fixtures/aihub-e2ee-vectors.json` | 上游 MIT E2EE 协议测试向量 |
| `docs/source-map.md` | 本文件：源码地图/索引（2026-12-30 新增，2027-01-01 build 137 工作树实测同步：208 Swift = 191 App + 17 Test；App 67,545 行 / 测试 5,351 行 / 331 用例；max `MarkdownView.swift` 1158） |
| `docs/xctest-plan.md` | XCTest 基建与纯逻辑单测计划（HarnessMobileTests unhosted、**22 个被测源文件闭包、17 文件 331 用例**、CI test job；build 133 新增 AIHubQueueRules、build 134 新增 HMSessionDeepLink 与 HMStreamRevealTests 三拆、build 135 新增 AIHubGoalRules 与 TypewriterSpeed，build 136 新增 HMChatTimelinePolicy（闭包 22），build 137 扩展至 49 用例；`HMMarkdownParseTests` 21、`ChatTimelineWindowTests` 22 legacy 暂留） |
| `docs/ui-unification-audit.md` | UI 统一与冻结规范 **v1.14**（结构/槽位/文案模板/能力位门控，UI 改动以此为准；build 136 仅加容器/性能注记、不升版：UIKit 非倒置列表 + 行状态外置 + revealBox 复用 + Markdown 快路径，均无视觉/槽位/文案/令牌变更；build 135 打字机速度设置/历史加载无缝/线路页精简/附件页统一/权限空态/运行环 live/归档韧性/性能修复不改视觉；build 133 排队条动作槽；build 134 打字机全程匀速/深链/纯拆分） |
| `AGENTS.md` | 仓库级稳定协作规则：门禁命令、命名/文件约定、WIP 永不提交清单、提交授权与 `_ref/` 只读 |
| `README.md` | 公开的当前状态 + 版本变更记录 + 目录说明 |
| `HANDOFF.md`（本地 gitignored） | 唯一当前事实源：状态/流程/命令/路线（新会话必读） |
| `HANDOFF-archive.md`（本地 gitignored） | 历史交接归档 |
| `.github/workflows/ios-unsigned.yml` | CI：`build` job（NodeMobile → npm install → check.py → XcodeGen → xcodebuild unsigned IPA）+ 独立 `test` job（HarnessMobileTests unhosted `xcodebuild test -scheme HarnessMobileTests`） |
| `.github/workflows/auto-retry.yml` | macOS runner 排队超时取消时自动重跑（同一 run 最多 3 次） |
| `project.yml` | XcodeGen 工程（iOS 26；CURRENT_PROJECT_VERSION 以此文件为准，当前 **137**；`HarnessMobileTests.sources` 含 **22 个 app 文件**（build 136 新增 `HMChatTimelinePolicy.swift`；另含 `AIHubQueueRules.swift` / `AIHubGoalRules.swift` / `HMSessionDeepLink.swift` / `TypewriterSpeed.swift` 等）+ 测试目录；含 HarnessMobileTests target/schemes 与 app `nodejs-project` excludes——XcodeGen `type: folder` 不消费 excludes，实际排除 tests 需 CI 清理） |

> 门禁口径（build 137）：CI 只跑 `tools/dev_checks/check.py` 与 `xcodebuild test -scheme HarnessMobileTests`；`HarnessMobile/DevChecks/` 的 **12 套** Python replay（official_process / timeline_window / stream_reveal / queue_actions / official_visibility / remote_terminal / markdown_table / goal_projection / permission_recovery / session_running_sync / archived_list_resilience / perf_drawer_sheet）为**本地/门禁手跑**，不在 CI。build 137 工作树本地实测：check.py 208 Swift PASS；12 套 replay 全部通过（stream_reveal 22 组 / official_process 135 / timeline_window 22 / queue_actions 90 / official_visibility 94 / markdown_table 16 / remote_terminal 23 / goal_projection 136 / permission_recovery 91 / session_running_sync 67 / archived_list_resilience 75 / perf_drawer_sheet 130）；Node `container-path-repair` 10/10。Windows 无 swiftc：Swift 真编译与 331 XCTest 靠 CI。
