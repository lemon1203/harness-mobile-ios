# Harness Mobile

仅自用的 iOS App：在 iPhone 本机运行 **官方 DeepSeek Harness（DSH）`web` profile**，SwiftUI 原生客户端直接调用官方 HTTP / WebSocket API；同时通过自实现的 AI Hub 直连（E2EE v2）远程连接自己的电脑。本机上与远程使用**同一套聊天 UI**，差异由统一状态协议与能力位（`capabilities`）表达。

> 唯一详细交接文档是工作区根目录本地 `HANDOFF.md`（gitignored，不提交）：包含当前构建/提交/CI 状态、固定团队与协作铁律、环境命令（推送 443 wrapper、CI annotations 查询）、完整架构、远程协议事实、已知限制、下一步路线和常见坑。新会话先读它。

## 当前状态（2026-12-30）

- **最新版本：build 107（旧容器路径自愈 + 7 项会话页/首屏体验修复，本次提交待推送）**。本轮内容：
  - **容器路径自愈**：重装/换签名后 iOS 容器 UUID 变化导致旧绝对路径残留、`session/create` mkdir 旧容器 EPERM（`failed to ensure project directory`）→ 新增 `nodejs-project/container-path-repair.mjs` 在引擎启动前清理/重映射 `workspace.json`、把旧容器 `session_projcache` 与 `sessions/<projectKey>` 项目目录隔离到 `$DSH_HOME/container-repair-quarantine/<stamp>/`（不删除）；`main.mjs` 引擎加载前 fail-soft 调用；`ChatStore+Sessions.swift` 加当前容器路径守卫（容器外 workspace 不传 `session/create`，回退 `cwd=workdir`）；新增 `container-path-repair.test.mjs` 8 用例回归。
  - **UI 7 项**：① 轮次导航跳第 1 轮失败根因为本机 `hold` 的 `followsTail=true` 把整段长历史铺进非 Lazy VStack；改本机/远程统一有界 `focus` 窗口 + 布局后 token 重试 + `ChatBottomFollow` 守卫（新增 `DevChecks/timeline_window_replay.py`）。② 顶部按 OpenCode 实现 `UIVisualEffectView + CAFilter(variableBlur)` 渐进模糊（新增 `HMHeaderBlurView.swift`；radius 8、safeTop+40→68 淡出、默认不盖实色 wash，含 Reduce Transparency/Increase Contrast/不可用回退）。③④ 首屏改为草稿页、冷启动直接恢复上次会话/远程会话不经根页抽屉动画（`drawerPresented=false`、`localDraftPage`、真实空白草稿会话写 last-chat；本地导航用 `LocalNavigationResult(.completed/.superseded/.failed)` + `startNewSession -> Bool` + `openFollow(expectedGeneration:)` + `localNavigationCommitVersion` 同步，修多轮抢占/墓碑/旧 follow 流污染）。⑤ 时间线用户拖动（含上滑翻页）即收键盘：`HMChatDragKeyboardDismissBridge` 仅在主 UIScrollView 的 pan `.began` 时 `resignFirstResponder`。⑥ 「深度求索中，用时 x 秒」抽为时间线尾部独立稳定行（对齐 fish-pocket `RunningIndicator`）。⑦ 根页运行中会话转圈从行尾移到标题前 14pt 槽（中心对齐文件夹图标列，attention/unread 圆点保持行尾）。
  - 审查：reviewer-1/reviewer-2（容器 Swift 守卫/Node 自愈）、reviewer-3（轮次跳转）、reviewer-4（渐进模糊）、reviewer-5（首屏启动，四轮复审后通过）、reviewer-6（键盘/状态行）、reviewer-7（根页转圈）全部通过；`check.py` PASS（160 Swift）、三套 replay 全 PASS、Node 回归 8/8 PASS、`git diff --check` 0、staged 敏感扫描 0；Windows 无 swiftc，未本地编译；CI #107/真机待验收。
- **build 106（`2f5f1db`，已推送；CI #106 编译通过）**：可维护性第八批/最后一批：拆分 `Root/HMRootContent.swift`。build 106 内容：
  - 纯结构拆分、零行为变化：`Root/HMRootContent.swift`（1,260 行）拆为 2 个文件、合计 1,262 行：`Root/HMRootContent.swift` 276（imports + 文档注释 + `HMRootContentView` 全部成员）、`Root/HMRootRemoteWorkspaceList.swift` 986（MARK 278 + 四个 private 辅助类型 RemoteVisibleGroup/RemotePromptKind/RemotePrompt/RemoteRootSheet + `HMRootRemoteWorkspaceList`（private→internal）+ 顶层 private func `remoteArchivedNotices`）。
  - 可见性放宽仅 1 处：`HMRootRemoteWorkspaceList` 由 private struct 改 internal（被 HMRootContentView 跨文件构造；合成 memberwise init 随 struct 变 internal，10 个非私有存储属性标签与调用点逐一相等）；基线 1,179/1,179 非空非 import 行全序逐行一致（唯一归一化差异即该 1 行）、0 丢失 0 多余；独立审查 `reviewer-8` PASS 无 P0/P1/P2；`check.py` PASS（159 Swift）、`verify_pure_move` v2 PASS（1,262 行）、两套 replay PASS、`git diff --check` 0（含新文件 EOF 空白检查）、敏感扫描 0；Windows 无 swiftc，未本地编译；CI #106/真机待验收。
  - 🏁 **本轮大文件拆分收尾**：全仓 159 个 Swift 文件、约 5.48 万行，**无 >1,200 行文件**（最大 `ChatView+Composer.swift` 1,013；其后 Root/HMRootRemoteWorkspaceList 986 / RemoteAddWorkspaceSheet 926 / RemoteConversationStore+ProcessTimeline 922 / OfficialProcessViews 904 / SessionInfoSheet 884 / RemoteConversationStore+ActivityProcess 872 / OfficialProcessPresentation 867）。由 build 99–106 的纯移动批次完成：RemoteConversationStore 5,881→10 文件、ChatStore 5,335→15、ChatView 4,353→13、RemoteConnectionsView 3,322→11、AIHubDirectClient 2,435→12、ContentView 2,100→4、ProvidersView 1,427→5、HMRootContent 1,260→2；另 `check.py` 加固（严格 import、跨文件 private/fileprivate、private 类型暴露含嵌套+多行签名、private(set) 跨文件写）与新增 `verify_pure_move.py` v2。
- **build 105（`ee59cee`，已推送；CI #105 编译通过）**：可维护性第七批：`ProvidersView.swift` 1,427 行 → 5 文件 1,431 行；仅 1 处 private→internal；`reviewer-7` PASS。build 105 内容：
  - 纯结构拆分、零行为变化：`ProvidersView.swift`（1,427 行）按顶层视图类型拆为 5 个文件、合计 1,431 行：`ProvidersView.swift` 264（MARK 模型供应商列表 + private ProviderEditorRoute + ProvidersView 全部成员）、`OfficialDeepSeekEditorView.swift` 151（MARK + OfficialDeepSeekEditorView，private→internal）、`ProviderEditorView.swift` 361（MARK + ProviderEditorView）、`FetchModelsView.swift` 264（MARK + FetchModelsView）、`ModelConfigView.swift` 391（MARK + ModelConfigView，含体内 Sections/Reasoning helpers/Save）。
  - 可见性放宽仅 1 处：`OfficialDeepSeekEditorView` 由 private struct 改 internal（被 ProvidersView 跨文件构造；显式 `init(chat:)` 随 struct 变 internal）；`ProviderEditorRoute` 保持 private 同文件；6 个顶层类型块逐字节等价（唯一差异即该 1 行）、0 丢失 0 多余；独立审查 `reviewer-7` PASS 无 P0/P1/P2；`check.py` PASS（158 Swift）、`verify_pure_move` v2 PASS（1,431 行）、两套 replay PASS、`git diff --check` 0（含新文件 EOF 空白检查）、敏感扫描 0；Windows 无 swiftc，未本地编译；CI #105/真机待验收。
- **build 104（`4e3056e`，已推送；CI #104 编译通过）**：可维护性第六批：`ContentView.swift` 2,100 行拆为 4 文件 2,110 行（ContentView 589 / ChatDetailView 537 / LocalSidebarPage 833 / HMRootUtility 151）；仅 2 处顶层类型 private→internal；`reviewer-6` PASS。build 104 内容：
  - 纯结构拆分、零行为变化：`ContentView.swift`（2,100 行）拆为 4 个文件、合计 2,110 行：`ContentView.swift` 589（根视图 ContentView 全部成员：6 @StateObject / 10 @State 等）、`ChatDetailView.swift` 537（聊天详情视图，含私有嵌套 ChatDetailSheet/LocalSessionInfoFollowUp、标题胶囊浮层、会话信息 Sheet）、`LocalSidebarPage.swift` 833（顶部 SidebarDeletePrompt/SidebarNotice/PendingSessionMenuAction 三个私有辅助 struct + LocalWorkspacePrompt/LocalSidebarAlert + 本机侧边栏页全部成员）、`HMRootUtility.swift` 151（HMRootAddWorkspacePresentation、HMRootUtilitySheet、RootProvidersPage、HMRootUtilityOverlay）。
  - 可见性放宽仅 2 处：顶层 `HMRootAddWorkspacePresentation`（`enum`）与 `HMRootUtilityOverlay`（`struct`）由 private 改 internal（被 ContentView.swift 跨文件使用/构造）；其余 5 个私有辅助类型只在 LocalSidebarPage.swift 内用保持 private；0 处 private(set) 改动；12 个顶层类型块逐块等价、0 丢失 0 多余、非可见性差异 0；独立审查 `reviewer-6`（kimi-k3.2-flash）PASS 无 P0/P1/P2；`check.py` PASS（154 Swift）、`verify_pure_move` v2 PASS（2,110 行）、两套 replay PASS、`git diff --check` 0（含新文件 EOF 空白检查）、敏感扫描 0；Windows 无 swiftc，未本地编译；CI #104/真机待验收。
- **build 103（`c5a2283`，已推送；CI #103 编译通过）**：可维护性第五批：拆分 `AIHubDirectClient.swift`（2,435 行 → 12 文件 2,486 行，最大 547）；放宽 29 处 private→internal（含 `AIHubServerFailure`）；`reviewer-5` PASS。build 103 内容：
  - 纯结构拆分、零行为变化：`AIHubDirectClient.swift`（2,435 行）拆为 12 个文件、合计 2,486 行、最大 547 行：`AIHubDirectClient.swift` 32（主类：`baseURL`/`paired`/`session`/`clockOffsetMs` + 4 个 static 常量 + `init`）、`AIHubDirectModels.swift` 117（6 个顶层模型类型）、`AIHubDirectError.swift` 193、`+Pairing` 140、`+Request` 228、`+Read` 63、`+Write` 170、`+Directory` 190、`+Messaging` 326、`+TransportSupport` 343（含 `AIHubServerFailure`）、`+Stream` 137、`+FileTransfer` 547（产物元数据/文件传输错误/私有 wire 类型 + 文件下载 extension）。
  - 可见性放宽 29 处全部 `private`→`internal`（20 个 static func、4 个 static let：apiBasePath/defaultTimeout/upperHex/probeSession、2 个实例 func：decryptEnvelope/currentTimestampMillis、2 个存储属性：session/clockOffsetMs、1 个顶层 struct `AIHubServerFailure`——因其被 internal 的 parseServerFailure/mapFailure 签名暴露且被 +Stream 跨文件调用）；`AIHubFileWire`/`AIHubPreparedFileRequest`/`AIHubRawFileSlice`/`AIHubFileRangeHeader` 仍 private 且与 FileTransfer extension 同文件；原类非 `@MainActor`、各 extension 不加标注；纯移动等价 2,486 行 0 丢失 0 多余 0 非可见性差异；独立审查 `reviewer-5` PASS 无 P0/P1/P2；`check.py` PASS（151 Swift）、`verify_pure_move` v2 PASS、两套 replay PASS、`git diff --check` 0（含新文件 EOF 空白检查）、敏感扫描 0；Windows 无 swiftc，未本地编译；CI #103/真机待验收。
- **build 102（`2651c69`，已推送；CI #102 编译通过）**：可维护性第四批：`RemoteConnectionsView.swift` 3,322 行拆为 11 文件 3,354 行（最大 588）；可见性放宽 32 处；`reviewer-4` 首轮 1 个 P0（internal `enqueueRefresh` 签名暴露 private 嵌套枚举）→ 修复后复审 PASS；`check.py` 暴露规则加固（嵌套 private 类型 + 多行签名）。build 102 内容：
  - 纯结构拆分、零行为变化：`RemoteConnectionsView.swift`（3,322 行）拆为 11 个文件、合计 3,354 行、最大 588 行：`RemoteConnectionModels.swift` 416（10 个顶层模型类型：ConnectionProfile/RemoteConnectionStatus/RemoteSessionRow/RemoteWorkspaceGroup/RemoteWorkspaceItem/RemoteDirectoryRoot/RemoteDirectoryEntry/RemoteDirectoryListing/RemoteWriteKey/RemoteSessionActivePrompt）、`RemoteConnectionState.swift` 568（主类：存储属性/嵌套类型/核心）+ `+WriteActions` 588（统一远程写动作）+ `+Directory` 188（目录浏览/新建）、`ConnectionRegistry.swift` 175、`RemoteConnectionsView.swift` 127（视图 + 同文件 private RemoteProfileRow）、`AIHubPairingSheet.swift` 400、`AIHubQRScannerScreen.swift` 85、`RemoteConnectionDetailView.swift` 520、`RemoteSessionRowView.swift` 62、`RemoteNetworkLinesSheet.swift` 225。
  - 可见性放宽 32 处（11 处 `@Published private(set)`→`internal(set)`、10 个 `private func`→internal、3 个 `private var`→internal、1 个 `private let`→internal、4 个 `private struct`→internal：三个顶层视图 + 嵌套 `ForkRetryToken`；审查 P0 修复另放宽 3 个嵌套枚举 `RemoteRefreshMode`/`RemoteRefreshOutcome`/`RefreshValidity` 为 internal）；纯移动等价 3,354 行 0 丢失 0 多余；独立审查 `reviewer-4` 首轮 1 个 P0（internal `enqueueRefresh` 签名暴露 private 嵌套枚举）→ 修复后复审 PASS 无 P0/P1/P2；`check.py` 同步升级（private 类型暴露规则覆盖嵌套 private 类型 + 多行签名拼接），PASS（140 Swift）；`verify_pure_move` v2 PASS、两套 replay PASS、`git diff --check` 0（含新文件 EOF 空白检查）、敏感扫描 0；Windows 无 swiftc，未本地编译；CI #102/真机待验收。
- **build 101（`7f2b5e3`，已推送；CI #101 编译通过）**：可维护性第三批：拆分 `ChatView.swift`（4,353 行 → 13 文件 4,427 行：主文件 356 + 5 个职责 extension + ChatTimelineSupport.swift + 6 个独立视图文件，最大 1,013 行）。build 101 内容：
  - 纯结构拆分、零行为变化：`ChatView.swift`（4,353 行）拆为 `ChatView.swift`（356 行：imports + `PendingImageAttachment` + `ChatView<Store>` 全部存储属性/computed/`body`）+ 5 个 `extension ChatView` 文件（`+Timeline` 772 / `+HistoryJump` 151 / `+EmptyState` 310 / `+Composer` 1,013 / `+SlashCommands` 126 行）+ `ChatTimelineSupport.swift`（448 行，12 个顶层辅助类型）+ 6 个独立视图文件（`GoalBarView` 81 / `TodoPanelView` 140 / `SessionStatsBar` 155 / `MessageBubble` 113 / `ApprovalSheet` 330 / `QuestionSheet` 432 行）；结果 13 个文件、合计 4,427 行，全部 <1,200 行。
  - 仅 86 行 `private`→`internal`（含 `@State` 等跨 extension 读写所需的存储属性、11 个顶层辅助类型、`QuestionSheet`；0 处 `private(set)` 改动）；基线等价 0 丢失 0 多余 0 非可见性差异；`check.py` PASS（130 Swift）、`verify_pure_move` v2 PASS（4,427 行）、两套 replay PASS、`git diff --check` 0、敏感扫描 0；独立审查 `reviewer-3`（kimi-k3.2-flash）PASS 无 P0/P1/P2；Windows 无 swiftc，未本地编译；CI #101/真机待验收。
- **build 100（`4320cd6`，已推送；CI #100 编译通过）**：可维护性第二批：拆分 `ChatStore.swift`（5,335 行 → 主文件 166 + `ChatModels.swift` 531 + 13 个职责 extension，合计 5,472 行）+ 升级 `check.py` + 新增 `verify_pure_move.py`；独立审查首轮 3 组 P0 → 修复后复审 PASS。build 100 内容：
  - 纯结构拆分、零行为变化：`ChatStore.swift`（5,335 行）拆为 `ChatStore.swift`（166 行：主类存储属性/4 个嵌套类型/`init()`/类收尾/`typealias ChatStore`）+ `ChatModels.swift`（531 行，39 个非 private 顶层模型类型）+ 13 个同类型 `@MainActor extension` 文件（`+Lifecycle` 398 / `+DraftSend` 257 / `+History` 290 / `+ProcessTimeline` 504 / `+ProcessIngest` 495 / `+Events` 562 / `+StatsPermission` 449 / `+Providers` 438 / `+WebSearch` 329 / `+Sessions` 335 / `+SessionDelete` 315 / `+TrashArchive` 212 / `+Workspaces` 191 行）；结果 15 个文件、合计 5,472 行，全部 <1,200 行。
  - 可见性放宽 128 处（84 处 `private`→`internal`、44 处 `private(set)`→`internal(set)`）；`SessionDeleteReceipt` 因被 internal 函数返回/跨文件消费放宽为 internal，`ProviderSettingsSnapshot` 仍 private 且随使用文件走；343/343 成员块等价、0 非可见性字符差异；独立审查 `reviewer-2` 首轮抓出 3 组 P0 编译错（14 个新文件 `import import X`、`nonisolated private static func eventSeq`/`storedOfficialDeepSeekKeyExists` 未放宽、`SessionDeleteReceipt` 暴露），`frontend-ios` 修复后复审通过（无遗留 P0/P1）；升级后的 `check.py` PASS（118 Swift）、`verify_pure_move.py` v2 PASS、两套 replay PASS、`git diff --check` 0、敏感扫描 0；Windows 无 swiftc，未本地编译；CI #100/真机待验收。
  - 工具：`tools/dev_checks/check.py` 新增严格 import 语法校验、跨文件 private/fileprivate 规则（任意修饰符顺序、`Self.`/`self?.`/插值裸调用、`private(set)` 跨文件写入）、顶层 private 类型暴露规则；新增 `tools/dev_checks/verify_pure_move.py`（纯移动等价校验：多重集 + 文件内子序列顺序 + import 合法/覆盖 + extension 所属类型）。两者已纳入 CI 静态检查。
- **build 99（`9b17803`，已推送；CI #99 编译通过）**：可维护性第一批：拆分 `RemoteConversationStore.swift`（5,881 行 → 主文件 284 + 8 个职责 extension + `RemoteChatView.swift` 706，合计 5,967 行）。build 99 内容：
  - 纯结构拆分、零行为变化：`RemoteConversationStore.swift`（5,881 行）拆为 `RemoteConversationStore.swift`（284 行：全部存储属性、嵌套类型、`init`、33 个 `@Published` 声明留在主类）+ 8 个同类型 `@MainActor extension` 文件（`+Lifecycle` 505 / `+ModelsPermissions` 398 / `+HistoryTimeline` 783 / `+ProcessTimeline` 922 / `+ActivityProcess` 872 / `+SendDraft` 630 / `+SSE` 690 / `+Attachments` 177 行）+ `RemoteChatView.swift`（706 行，原样移出）。结果 10 个文件、合计 5,967 行，全部 <1,200 行。
  - 仅放宽可见性 197 处（165 处 `private`→`internal`、32 处 `@Published private(set)`→`internal(set)`；含字符串插值裸调用的 `diagnosticErrorSummary`/`diagnosticHistorySummary` 等）；基线 5,880 行逐行/357 个成员等价核对 0 丢失 0 重复 0 非允许差异；`check.py` PASS（104 Swift）、两套 replay PASS、`git diff --check` 0、staged 敏感扫描 0；独立审查 `workbuddygjb/kimi-k3.2-flash` PASS 无 P0/P1/P2；Windows 无 swiftc，未本地编译；CI #99/真机待验收。
- **build 98（`cbdd014`，已推送；CI #98/真机结果未回传）**：`ChatView.swift` 实时活动块条件改读 `snapshot.messages.last`（`ChatMessage`）判断尾部角色与活动组，修 CI #97 的 `value of type 'UUID' has no member 'role'` 编译错；同步 README 架构段为 build 97 当前能力。
- **build 97（`4d8ca36`，已推送；CI #97 build 失败于 ChatView.swift:929，由 build 98 修复）**：修 #96 编译错。build 97 修复：
  - `ApprovalInfo` 新增的 `approvalId/fact/factHighlight/command` 从带默认值的 `let` 改为 `var`，让 Swift memberwise 初始化器真正接收第 6–9 个参数（远程审批卡构造不再报 extra arguments）。
  - `ChatLoadOlderTrigger` 远程窗口展开调用改为 `load:` 在前、`lead: 1` 在后，符合 memberwise 参数顺序（不再报 argument 'load' must precede argument 'lead'）。
  - 验证：`check.py` PASS（95 Swift）、两套 replay、`git diff --check` 0；Windows 无 swiftc，未本地编译；CI #97/真机待验收。
- **build 96（`81f14e6`，已推送；CI #96 build 失败于两处参数顺序，由 build 97 修复）**：远程审批/提问交互 + #95 编译修复。build 96 内容：
  - **远程审批**：接 SSE `approval/requested|resolved` 与 `POST approval/respond`；审批卡展示官方字段（toolName、reason、fact/factHighlight、command 原文，command 可展开/等宽/选择），仅“允许一次/拒绝”两个插件真实支持的动作，不造 Always/remember；提交失败/409 not-pending/403 保留卡片并在卡内显示真实错误，`accepted:true` 才清卡；在途作答绑定会话/卡身份令牌，换卡/resync/结算后旧请求不会清掉新卡或写错错误；resync 清挂起卡，重连由插件补发。
  - **远程提问**：接 SSE `question/requested|resolved` 与 `POST question/respond`；新增原生 Sheet 问题卡：题头/题干（displayQuestion 本地化优先）、detail（Markdown/code/diff）、真实 http/https links、单选/多选选项与推荐标记、自定义输入（审批类 intent 隐藏，宿主不授权自由文本）、每题跳过/跳过全部、提交可用性、错误保留卡内；按官方 `{answers:[{id,selected,custom?}]}` 回传（单选 custom→selected:[]，多选保留选择+custom，跳过→selected:[]；推荐后缀仅在不与其它选项冲突时剥离）；换卡 `.id` + 草稿重置，避免串题。
  - **#95 编译修复**：`ChatView.swift` 的 `ChatTimelineRenderSnapshot.init` 非法 `for … where …, let turn` 改为合法循环 + `guard let turn`，语义不变；`grep` 全工程无同类模式。
  - **验证**：`check.py` PASS（95 Swift）、两套 replay、`git diff --check` 0；Kimi `workbuddygjb/kimi-k3.2-flash` 独立审查（无 P0，P1/P2 已修）；Windows 无 swiftc，未本地编译；CI #96/真机待验收。
- **build 95（`342f4e7`，已推送；CI #95 build 失败于 ChatView.swift:345，由 build 96 修复）：官方过程/运行状态对齐、上下文压缩折叠、远程非图片文件附件、顶部遮罩与长会话性能。**
  - **过程与运行状态**：聊天 UI 隐藏历史重建降级说明；过程组展开内容整组收进圆角卡；思考/工具行只留官方标题；鱼尾用官方 60 帧 APNG 精灵图 3.0s 循环；运行态文字/鱼尾改官方亮/暗蓝，过程标题/计时文字改 15° 左→右高光带扫过；复制/用量/时间只在每轮收口后的最终助手回复显示。
  - **上下文压缩**：远程 compaction 行不再展开完整摘要，改官方式单行 marker（上下文已压缩 · 已压缩 N 条历史记录…），点按后用独立 sheet 查看完整摘要 Markdown；running/failed 有对应状态。
  - **远程文件附件**：`+` 菜单新增非图片文件附件；文件经 `upload/begin→chunk→finish` 上传到电脑端本会话收件箱，以 `@路径`（含空格 `@"路径"`）随 text 发送；支持纯文件/图文混发，失败/取消恢复文字+图片+文件草稿并保留暂存，成功后清理暂存。
  - **顶部遮罩/长会话性能**：顶部遮罩改纯 `HMColor.canvas` wash，顶部到胶囊纯色、胶囊下方 smoothstep 渐隐（无灰雾/硬边）；长会话改为有界双向窗口（最多 48 行）逐段渲染，跳第一轮只聚焦目标附近；渲染快照消除每行全量消息扫描；远程 messages 缓存/增量历史/flow 版本缓存/`jumpToTurn` 批量暂存发布；翻页/跳转改单次 contentOffset 增量补偿。
  - **验证**：`check.py` PASS（95 Swift）、两套 replay、`git diff --check` 0；第一轮独立审查 `workbuddygjb/hy4.1-flash` + 二轮聚焦 `workbuddygjb/kimi-k3.2-flash` 的 P0/P1 全部修复；Windows 无 swiftc，未本地编译；CI/真机待验收。
- **build 94（`bbe9ea7`，已推送）：远程历史图片加载/缓存/画廊 + OpenCode 查看器。**
  - **远程历史图片**：新增 `AIHubDirectClient.fetchSessionAttachment`（POST `session/attachment {sessionId, attachmentId}`，v2 E2EE JSON）；新增 `RemoteAttachmentCache`（只接受 `sha256:<64位小写hex>`，Caches/`HarnessMobileRemoteAttachments`，后台读写、`.atomic`，**64MB 磁盘上限 + 按修改时间清理旧普通文件**，当前写入文件永不删除）；`RemoteConversationStore` 订阅 `history.$items` + load/refresh/loadOlder 补触发，磁盘优先→网络→写盘，内存 cache/loading/failed/tasks/epoch，取消/失败不串写；历史 user/assistant 图片都填入 `ChatMessage.images`（兼容 `inlineData`），`conversationRow` 注入真实缩略图并在 `ChatView` 接入会话画廊；`SessionMediaSheet` 远程快照收录已加载图片。
  - **画廊/预览对齐 OpenCode 默认查看器**：黑底；画廊初始隐藏 chrome（单图预览初始显示、VoiceOver 强制可见），单击图片/占位切换；左上 50pt 圆形玻璃关闭、顶部居中真实文件名（15pt medium、middle 截断、无 1/N 计数）、右下 48pt 高交互玻璃胶囊内保存→分享各 44×44（17pt medium 白图标，未就绪/保存中禁用 0.35）、顶部反馈；下滑拖拽图片向 0.6 缩小且 chrome 淡出，状态栏只随控件显隐；`ZoomableImageView` 增加 onSingleTap（require doubleTap fail）；画廊解码缓存按 id+字节数+hash+failed，换页 HMHaptics.select，saveToken 防快速切页回调串写。
  - **验证**：`check.py` PASS（95 Swift）、两套 replay ALL PASS、`git diff --check` 0；步骤1/2 独立审查均无 P0/P1，P2 已修复；Windows 无 swiftc，未本地编译；CI/真机待验收。
- build 93（`ee9427f`，已推送）：助手输出去自造占位/无头像全宽 + 聊天流去文件卡片/远程 75ms 合并 + 实时思考详情叠加/节流刷新；官方 DSH 文案与组件保留；CI/真机待验收。
- build 92（`e739ad4`，已推送）：远程图片附件发送（`supportsComposerAttachments`=图片能力、`supportsFileAttachments` 仅本机；`uploadImage` v2 分片 + `sendMessage` text+image ≤1.5MB 内联/大图 uploadId；远程草稿 text+images、乐观图片/回声/历史本地像素、上传取消与失败/不确定恢复、远程 `+` 图片入口）；CI/真机待验收。
- build 91（`9276ae9`，已推送）：会话页主体排版与过程卡打磨（`HMChatMetrics`；`HMUserBubbleLayout` 78% 尾对齐/短文本收缩；Markdown 17pt/4.5 行距；代码 15pt 等宽；时间线 16/20 节奏；过程卡 14/10 与 4/8/12）；CI/真机结果未回传。
- build 90（`7ca9ecd`，已推送）：会话交互与配对修复（配对页右滑、键盘 UIKit 容器、顶部模糊、OpenCode 式输入栏）；**CI #90 `build` 成功，用户真机测试通过**。build 90 修复：
  - **配对页右滑返回**：`AIHubPairingSheet` 的 Form 补 `.hmEnableInteractivePop()`，根页配对页右滑/返回按钮共用向右退出，配对中仍禁右滑。
  - **键盘弹起/收回过渡**：移除卡片层 SwiftUI `keyboardOverlap` padding 与逐帧 hosting root 重设，改标准 `HMDrawerHostController` containment + `HMDrawerKeyboardContainer` 的 UIKit 单层 frame 动画；`HMKeyboardAnimation` 共享真实 duration/curve 同步统计条与输入栏；只跟踪聊天输入框的键盘，抽屉接管/打开时收键盘并归零。
  - **顶部模糊**：`HMChatHeaderBackdrop` 改 `.ultraThinMaterial` + canvas wash，从屏幕最顶端覆盖到 `safeTop + 64`（胶囊下沿 `safeTop + 52`），末端渐隐；Reduce Transparency / Increase Contrast 保留降级。
  - **输入栏对齐 OpenCode**：`HMComposerMorphLayout` 未点击/空草稿为 44pt 单排，聚焦/有草稿/附件/模型 sheet 时展开两排（12pt + 8pt 间距 + 44pt 控件行）；发送/停止/`+`/mic 图标尺寸与 34pt 圆对齐，只保留单层玻璃；展开态模型 chip 点击打开 `ModelPanelView`；远程 `+` 与全端语音为诚实占位提示；保留只读栏、忙碌发送、停止与草稿隔离。
  - **验证**：`check.py` PASS（93 Swift）、两套 replay ALL PASS、`git diff --check` 0；独立审查 P0/P1 清零；Windows 无 swiftc，未本地编译；CI/真机待验收。
- build 89（`e6489d6`，已推送）：修 build 88 CI 参数顺序编译错（`onOpenModePanel`/`onOpenPermissionPanel` → `topContentInset` → `jumpMessageID`），功能不变；CI/真机结果未回传。
- build 88（`dd9bab6`，已推送）历史修复内容：
  - **键盘/安全区根因**：`HarnessMobileApp` 的窗口探针通过协议擦除锁定 WindowGroup 根 `UIHostingController.safeAreaRegions = .container`（排除 keyboard、保留 container），抽屉/聊天内容宿主同样 `.container` + `sizingOptions = []`，移除手动安全区 padding 双算；`HMDrawerCardLayer` 只保留一层完整 `keyboardOverlap`。目标：键盘不再整页顶起，搜索栏不进灵动岛，输入栏贴键盘，统计条恢复 build 85 的贴底位置。
  - **权限图标对齐**：`PermissionPickerSheet` 恢复统一 22×22 `HMPermissionGlyph` 固定 leading 列，标题/图标垂直居中，说明与标题同 x，选中勾在右侧不挤文字。
  - **远程智能体团队协作**：`AIHubDirectClient.setTeamMode` 接 `POST /session/team-mode`；`RemoteConversationStore` 从 `/session/stats` projections `agentTeam.enabled` 读取、按 `agentTeam` 键显示能力，切换走真实接口并映射 `host-unavailable`/`TEAM_LEAD_REQUIRED` 真中文错误。
  - **聊天页单页头部**：本机 `ChatDetailView` 与远程 `RemoteChatView`（抽屉模式）去掉 `VStack { header; ChatView }`，ChatView 铺满整页，返回/胶囊/更多按钮以叠层放在同一页顶部；`ChatView` 增 `topContentInset`（56pt）+ 顶部柔和渐变 `HMChatHeaderBackdrop`，消息滚动可进入头部后方；轮次导航/远程翻页锚点自动下移避开头部。
  - **扩展/设置/添加远程电脑整页一致**：移除 utility `.fullScreenCover`；扩展、设置、供应商、添加远程电脑（配对）/修复配对统一根层自管全屏右侧推入 overlay（`HMRootUtilityOverlay`），右滑/返回统一向右退出，配对中禁止返回/右滑；配对页从底部 `.sheet` 改为同款独立整页。
  - **验证**：`check.py` PASS（93 Swift）、两套 replay ALL PASS、`git diff --check` 0；Windows 无 swiftc，未本地编译；build 88 CI #88 编译失败由 build 89 修。
  - **键盘（根页搜索/灵动岛 + 输入栏间距）**：`HMHalfDrawerContainer` 将抽屉与聊天内容分别交给独立 `UIHostingController` 托管，`safeAreaRegions = []` 固定窗口 bounds；显式注入 `AppSettings`/`TaskNotificationPreferences`/`TaskNotificationCoordinator` 与 `scenePhase`；窗口安全区单点施加，聊天只保留一层手动 `keyboardOverlap`，消除 SwiftUI 自动键盘避让与手动 padding 双算。目标：搜索栏/标题/列表/底部胶囊不被顶起、输入栏贴键盘上沿约 6pt。
  - **会话信息卡**：Agent 权限行移到模型行上方；移除卡片内「默认权限」（只在设置→默认权限保留）；权限 Picker 去掉「Agent 权限」标题/右上 X/自绘玻璃叠层，改原生 sheet 表面 + 自适应 detent；统一宽度（18/28/24、maxWidth 640）、行胶囊（callout/radius 20/minHeight 48/h16）与 22pt 图标规格。
  - **模型切换卡**：`ModelPanelView` 去掉固定 340 宽与自绘玻璃，所有入口（本机/远程会话信息卡、输入栏模型 pill、header 菜单）统一底部原生 `.sheet`，移除标题胶囊下方浮层；与胶囊卡/权限卡同宽、自适应高度、同字号图标与行胶囊；保留模型列表、推理滑条、团队开关与真实错误。
  - **远程 Agent 权限**：新增 `RemotePermissionSupport.swift`，通过 `/session/send` 的官方 `/permission` 命令桥接 + `/session/messages` 短轮询解析当前档位/可用档位；`RemoteConversationStore` 接入权限状态、SSE `permission/preset` 同步、input/在线/非归档/非发送门控与真实错误；权限桥接命令行从聊天时间线过滤，首次加载/打开信息卡按需触发。
  - **轮次导航编号**：展示轮号改为完整大纲排序后的 1-based 序号（不再用 `wire turn + 1`），首卡固定“第 1 轮”，与“共 N 轮”一致；纯数字搜索按显示轮号匹配，筛选不重编号；wire turn/seq 跳转载荷不变。
  - **验证**：`check.py` PASS（93 Swift）、两套 replay ALL PASS、`git diff --check` 0；Windows 无 swiftc，未本地编译；build 86 CI #86 编译失败由 build 87 修；build 87 真机反馈由 build 88 修。
- build 85（历史，`15d5c7f`）：build 84 真机 7 项整改——根 ZStack 柔性 `Color.clear` + `.ignoresSafeArea(.all)`、App 根 keyboard ignore；会话信息 Sheet 改原生 sheet 表面；回补 Agent 权限/默认权限两行 + 玻璃 PermissionPicker（危险值二次确认）；根页延迟 ≤80 绿/80–200 橙/>200 红；本机行 运行中/启动中/异常；底部 `plus`→`desktopcomputer`；**CI #85 编译通过**，真机反馈 4 项由 build 86 修。
- build 84（历史，`08c8759`）：build 83 真机 4 项 + 会话卡片对齐 OpenCode —— `HMDrawerHost` 键盘隔离（已被 85 回退）、标题 `layoutPriority(1)` + 折叠态玻璃容器 `fixedSize` 不截断、会话信息 Sheet 原生 `HMGlassContainerModifier` 玻璃卡片 + 内容实测高度自适应 detent + 字号/图标/行胶囊按 OpenCode 对齐、底部五键 44→48pt/图标 20→22pt/占位 60→64；**CI #84 编译通过**，真机反馈 7 项由 build 85 修。
- build 83（历史，`403133e`）：修 build 82 CI 唯一编译错（`RemoteConversationStore.swift:4128` `history` 不在作用域）：`RemoteConversationStore` 新增 internal 只读 `remoteMediaSnapshot`（内部仍为 `SessionMediaSnapshot(remoteHistoryItems: history.items)`），`RemoteChatView.remoteSessionInfoModel` 改用 `store.remoteMediaSnapshot`；已推送，**CI #83 编译通过**。
- **build 82/83 功能基线（build 86 保持）**：build 82 完成 build 81 真机反馈整批整改：
  - **扩展/设置全屏页左缘右滑返回**：新增 `hmInteractiveDismissOnSwipe()`（`InteractivePopGesture.swift`）；在所属 `UINavigationController.view` 安装 `UIScreenEdgePanGestureRecognizer(.left)`，仅 `viewControllers.count == 1` 的全屏根页启用，跟手平移整页，过阈值/快速右滑动画滑出后调用 SwiftUI `dismiss()` 关闭 fullScreenCover；未过阈值/取消弹簧回弹；push 子页后自动禁用、让系统原生 interactive pop 先回设置/扩展根页，回根页后重新启用。接入 `ExtensionsView`、`SettingsView`、`RootProvidersPage`（模型与供应商直达）；保留顶部返回按钮与其他 pushed 页行为。
  - **根页搜索键盘隔离 + 聊天输入键盘恢复**：`HMHalfDrawerContainer` 根容器始终忽略键盘安全区并移除固定全屏 frame/clipped；抽屉层固定窗口 `safeArea.top`/全屏并始终忽略键盘（搜索栏/标题/列表/底部胶囊不被键盘顶起）；聊天卡片关闭时自己监听键盘 frame，把 `max(0, 停靠键盘重叠高度 - window safeArea.bottom)` 作为额外底部 padding 只加给聊天内容，抽屉打开/拖动/搜索时不施加、也不记录抽屉自己的搜索键盘（关闭抽屉时聊天栏不会先跳一下）。本机/远程聊天输入栏、发送栏、pending 控件随键盘上浮；拖抽屉一半取消仍保留聊天键盘避让。
  - **会话信息 Sheet 改固定紧凑半屏真玻璃**：默认 detent 约屏高 54%（上拉 `.large`），内容超长在卡片内滚动；`.presentationBackground(.clear)` + `HMSheetGlassBackground`（`.ultraThinMaterial` + 低 alpha tint）和低 alpha 半透明卡片底，透出底层聊天。只保留头部状态点 + 23pt 粗体标题（最多 3 行）+ 一行工作区/真实路径、六个固定图标位（置顶 / 未读占位 / 静音 / 压缩占位 / 分叉 / 分享占位，占位点击 2 秒轻提示并 VoiceOver 播报）、模型行、媒体行、任务提醒 Toggle + 极短单行说明（总开关关闭时也有明确提示）、仅本机的红色「移入回收站」（远程隐藏）；无顶部标题/X/Context/成本/统计/轮次导航。成功提示约 4 秒自动消失，错误保留。
  - **媒体 Sheet 按 OpenCode 结构重做**：自绘顶栏（左 44pt 圆形玻璃布局切换、中「媒体」、右 44pt 圆形玻璃关闭；布局按钮仅在媒体 Tab 显示，网格模式图标 `list.bullet`、列表模式 `square.grid.2x2`）；三段胶囊 Tab `媒体 / 文件 / 链接`；媒体默认 2 列真实已加载图片缩略图网格，可切列表（缩略图 + 真实文件名/「图片」+ `图片 · 你/助手/工具` + chevron），点开全屏预览；文件复用 `ArtifactFileCard`（本机 QuickLook/分享/复制路径，远程按需查询/分片下载校验）；链接为真实正文 http/https 链接（去尾部标点、系统打开）；远程仅有图片元数据而手机端尚未加载像素时绝不造假图，空态如实说明数量；底部固定尾注「仅显示已加载消息中的媒体、文件与链接；更早消息尚未加载或搜索」。
  - **切换会话先挂载再关抽屉**：新增 `drawerCloseToken` 与 `closeDrawerAfterMountedPage(expected:)`。本机 `await chat.switchSession` 成功、远程同步切换 `activeChat`/`activeRemoteRow`（不等待慢网络）后，先在抽屉仍打开时挂载目标聊天页并让出主队列 + 约两帧（32ms）稳定首帧，再 `drawerPresented = false` 启动关闭弹簧；token 防快速连选/旧回跳误关；手动选会话、冷启动恢复、通知回跳统一走该路径。
  - **菜单去 `…` 与提示生命周期**：所有长按菜单、操作按钮、VoiceOver 动作去末尾 `…`（标签、任务提醒、重命名工作区、添加目录、删除工作区、彻底删除等），远程行尾仍不显示 `…`；远程 `createSession` 成功不再设置持久绿色提示（`finishSuccessfulWrite(successText: nil)`）；其余远程成功提示与卡片成功提示约 4 秒自动消失（`clearActionSuccess()` / token 校验），错误提示保留；本机新建会话保持无提示。
  - **本机工作区菜单补齐**：本机工作区长按为置顶/取消置顶、任务提醒、重命名工作区、添加目录、删除工作区；`ChatStore` 新增真实 `workspace/rename`、`workspace/delete`（仅删登记、保留目录与会话并刷新归属）；本机 DSH 0.3 无多目录工作区 API，「添加目录」保留菜单并明确提示「当前本机引擎不支持多目录工作区」；本机侧栏会话重命名、运行中归档确认、工作区重命名/添加目录/删除统一到一个 alert 调度，成功/失败走现有 banner。
  - **远程根页左下「新建工作区」走远程专用流程 + 空远程工作区显示**：按 `selectedSource` 分流，本机仍 `AddWorkspaceView`；远程打开新 `RemoteAddWorkspaceSheet`（`profile` + `registry.state(for:)`），只调用远程目录/工作区接口，绝不调用本机 `ConversationStore`、不建本地目录、不回落本机。`directory/roots`（单根自动进入、多根选择）→ `directory/list`（面包屑、上一级、主目录、根目录、刷新、隐藏文件夹开关、`truncated` 提示、空目录、真实错误与重试）→ `directory/create` 新建单段文件夹（空/`.`/`..`/分隔符本地校验，失败显示真实中文错误，成功后刷新列表）→ `workspace/create` 登记并可选 `workspace/rename`（名称预填目录名、可清空沿用远端自动标题）。`files.write` 已知缺失时仍可浏览但禁用新建/创建并提示；离线/需重新配对显示真实状态与重试；`isCreatingWorkspace` 覆盖创建+改名+刷新全程 loading/防重复；创建成功但改名/刷新不完整时保留根页真实提示、不误报创建失败。远程列表以真实 `/workspaces` `workspaceItems` 为权威，显示 0 会话空工作区（计数 0、可折叠、长按菜单、右侧 `+` 新建会话），搜索或仅归档筛选时隐藏空壳，`workspaceItems` 为空时保留旧分组降级。
  - **远程目录/工作区协议与状态层**：`AIHubDirectClient` 新增 `directoryRoots()`、`listDirectory(path:)`、`createDirectory(path:name:)`、`createWorkspace(path:)` 与 `directory-picker/*`、`workspace/invalid-path` 中文错误映射；`RemoteConnectionState` 新增 `RemoteDirectoryRoot/Entry/Listing`、`fetchDirectoryRoots(profile:)`、`fetchDirectoryListing(path:profile:)`、`createRemoteDirectory(parentPath:name:profile:)`、`createWorkspace(path:title:profile:)`、`RemoteWriteKey.newWorkspace`、`isCreatingWorkspace`、`clearActionSuccess()`；`RemoteWorkspaceItem.item(from:fallbackPath:)` 统一解析。
  - **历史验证（build 82/83）**：`check.py` PASS（92 个 Swift 文件、JS/JSON/YAML 通过）；两套 replay ALL PASS；`git diff --check` 通过；Windows 无 `swiftc`/Xcode，未本地编译；CI #82 build 失败（`history` 不在作用域）由 build 83 修，CI #83 编译通过；build 83 真机反馈即上述 4 项。仍未接：APNs/后台推送、真实未读/已读、远程删除/回收站、远程审批/提问交互、附件上传、远程图片像素加载（当前诚实空态）、Compact/完整导出、本机多目录工作区（DSH 0.3 不支持）。
- build 82（历史，`cb2d2f6`）：build 81 真机反馈整批整改（即上方功能基线：扩展/设置全屏页左缘右滑、会话信息固定紧凑半屏、媒体 Sheet 重做、切换会话先挂载再关抽屉、菜单去 `…` 与提示生命周期、本机工作区菜单补齐、远程新建工作区专用流程 + 空远程工作区显示）；CI #82 编译失败，由 build 83 修。
- build 81（历史，`3b44c98`）：修 build 80 CI 唯一编译错：`RemoteConversationStore.remoteStatePublisher` 对 `remoteStateProvider?()` 结果再解包一层；行为不变。
- build 80（历史，`4b36834`）：修复 SideStore 原生新装后无官方 Key/无模型时被误判“未就绪”而卡在「正在连接引擎/本机连接中」：
  - `ChatStore.setUp` 不再因 `selectedModel == nil` 提前返回；`models/catalog` 读取改为 best-effort；握手/事件通道/工作区 follow 就绪后，无论模型目录/官方 Key 是否存在都落默认工作区、置 `isReady = true`、清空 `errorText` 并 `loadSessions()`；无模型时仅不绑定模型/不发送，抽屉、会话列表、设置、扩展正常可用。
  - `parseCatalog` 过滤空 provider/model，目录为空时清空陈旧 `selectedModel/selectedEffort`；默认不匹配但原选择仍在目录中时保留（effort 仍有效才沿用）。
  - `refreshAfterProviderChange` 在无模型/删供应商后不再把 `isReady` 置回 false；无模型清空 error 且不调用 `applyModel`，新配置出现模型后再按真实逻辑应用并显示错误。
  - `send` 数据层增加 `selectedModel != nil` 保护（无模型不发送、不写假消息）；ChatView 发送按钮保持禁用。
  - 根内容顶部新增「还没有可用模型」提示卡（`chat.isReady && models.isEmpty/selectedModel nil`，任意来源可见）：说明引擎已启动，请添加 DeepSeek 官方 API Key 或自定义供应商；按钮「去配置模型」直达 `RootProvidersPage`（复用 `SettingsModelProvidersPage`，带左侧返回关闭）。配置官方 Key/自定义供应商保存后自动刷新目录，提示卡消失、模型与发送恢复，无需重启。
  - 设置引擎卡在本机就绪后显示「引擎运行中」；只有真正握手失败才走 build 79 的错误显示/重试/诊断；Keychain 不做跨容器读取或绕过。
  - `check.py` PASS（91 Swift + JS/JSON/YAML）、两套规则回放 PASS、`git diff --check`/敏感扫描通过；Windows 无 swiftc，**未编译/未真机**。CI #80/真机待验收。
- build 79（历史，`04e5d3c`）：键盘不顶抽屉、左下真融合胶囊、冷启动首滑轻量化；远程去可见 `…` 回归长按 + 工作区 `+` 真实新建会话；会话信息改紧凑半高玻璃卡（占位/双端模型切换/媒体/任务提醒/本机删除）；SideStore 本机连接错误显示/重试/诊断：
  - **键盘不再顶起抽屉**：抽屉层改为固定全屏 `HMDrawerLayer` 始终忽略键盘；聊天卡片层仅在抽屉打开/拖动时忽略键盘，关闭后恢复聊天输入栏键盘避让。根页底部两枚胶囊改为固定占位高度（60pt）overlay，搜索聚焦时只淡出/禁命中，不增删布局高度；顶部搜索圆/胶囊、取消、列表和底部栏在键盘弹出时保持不动。
  - **左下真融合胶囊**：移除左侧 `Menu`，改为两个普通 `footerButton` 同处 `GlassEffectContainer(spacing:0)` + 同一 `glassEffectUnion`，真正形成 88×44 胶囊；调节弹原生 `.confirmationDialog` 三态筛选（当前项带勾），文案/持久化不变。
  - **冷启动首滑轻量化**：拖动 `progress/activeDrag/起点/预测` 移入 `HMDrawerMotionModel`，只有 `HMDrawerLayer`/`HMDrawerCardLayer` 两个轻量观察层逐帧更新，根 body/列表/聊天页不参与；首滑路径移除 `HMHaptics.prepare()`，改容器出现后延迟 450ms 预热；保留 1:1 跟手、release 弹簧、单次 `.snap`、取消回位、灰闪修复。
  - **远程列表回归长按**：删除远程工作区/会话行尾可见 `…` 菜单与 `…` overlay；远程会话仅长按/无障碍动作（标签、任务提醒、置顶/取消置顶、重命名、分叉、复制 ID、刷新、归档/取消归档，按权限/pending/离线门控）；远程真实工作区整行长按包含置顶/取消置顶、任务提醒、重命名工作区/添加目录/删除工作区。工作区行尾改为真实 `+` 新建会话（`dispatch` 权限；本地同款 15pt 无圆底 44pt 热区）：调用真实 `/session/new`（workspaceId），成功 fresh 刷新并打开返回的真实新会话，不把空白假行塞进列表；pending/离线/权限状态明确。
  - **会话信息 Sheet 重做（按参考紧凑玻璃卡）**：去顶部「会话信息」标题/右上角 X/整页导航壳/状态文字/重复路径/Context/成本/统计入口；内容自适应高度的半高 Sheet（`.height(...)` + `.large`，下拉条，`.presentationBackground(.ultraThinMaterial)`，卡片低对比半透明表面）。头部是状态点 + 23pt 粗体会话名 + 一行「工作区/项目名 + 真实路径」（本机取真实工作区/cwd，远程取真实工作区项/cwd，单行中间截断）。
    * 六个固定图标位：**置顶**（本机/远程真实）、**未读**（占位 0.42 透明，点击轻提示未接入，不造假）、**静音**（本机任务通知会话 override，三项全关/恢复跟随）、**压缩**（占位）、**分叉**（本机/远程真实，运行中/权限/归档禁用说明）、**分享**（占位，提示未接入）。占位/禁用提示 2 秒消失并 VoiceOver 播报。
    * 详情卡只保留**模型**一行：本机沿用 `ModelPanelView(store: chat)`；远程接 `session/models` + `session/select-model`（`RemoteConversationStore` 目录/当前选择/effort/切换，`input` 权限与目录可用性门控，失败保留原选择并显示真实错误），两端都可切换。
    * 下方：**媒体**（文件与链接：真实已加载 `presentedFiles/changedFiles` 与正文 http/https 链接，复用 `ArtifactFileCard`/远程下载校验与系统链接；空态「暂无文件或链接」，不编造假文件）；**任务提醒** Toggle（会话级「始终提醒」= 三项全 true / 关=清除覆盖跟随全局/工作区；与静音联动；说明仅本机进程存活且收到真实状态变化时提醒、后台锁屏未接、总开关在设置→通知）；**删除**仅本机显示红色「移入回收站」（确认 + 运行/发送中拦截 + 真实 `moveSessionToTrash`，失败如实提示），远程无删除/回收站端点整行隐藏。
  - **SideStore 本机连接诊断**：`ChatStore.retryConfigure(launchURL:)` 不重启 Node 重试认证/初始化；握手/初始化失败原因脱敏追加到 `engine.log`（`LocalConnectionDiagnostics`）并存最近 20 条 UserDefaults；根页本机数据源行与设置引擎卡在 `engineReady && !chat.isReady` 时显示真实错误 `chat.errorText` 并提供「重试/重试连接本机引擎」。本机回环/ATS/端口与 Node 启动逻辑未改。
  - **验证与边界**：`check.py` PASS（91 个 Swift 文件；import 白名单含 `UserNotifications`）、`official_process_replay.py` / `remote_terminal_replay.py` PASS、`git diff --check`/staged 敏感扫描通过；Windows 无 `swiftc`，以上仅为静态检查与规则回放，**不代表 CI 或真机通过**。锁屏/后台 APNs、真实未读/已读、Compact/真实导出、远程删除/回收站、完整媒体索引、远程审批/提问/权限/团队/附件上传仍后置，不造假。CI #79 与真机验收待结果。
- build 78（历史，`21b5757`）：根页方案 1 与 16pt 外轨、灰闪修复、本地标签与置顶工作区、远程真实写动作/权限错误/`fresh=1` 刷新、首版会话信息 Sheet、本地任务通知与设置；`check.py` PASS（89 Swift）。
- build 77（历史）：顶部搜索 morph/滑杆、持久 progress 滑动与单次 `.snap`、归档留在原工作区/远程按 `/workspaces` `sessionIds` 分组、长按归档/取消归档与远程只读菜单、文件夹折叠箭头。
- build 76（历史）：修 build 75 CI 唯一编译错：`HMRootContent.swift:409/414/419` 文件级 `remoteArchivedNotices` 访问 `@MainActor` 的 `RemoteConnectionState` 属性，补 `@MainActor`；行为不变。
- build 75（历史）：抽屉全屏/层级倒置/跟手动画与触感；三态归档筛选；长按归档/取消归档 + 运行环；根页字号比例；本机/远程头部 44pt 圆按钮与 22pt 间隙；扩展/设置左侧返回；远程归档行真实恢复；CI #75 编译失败由 76 修。
- build 74（历史）：修 build 73 CI 的 `activeChat` 关联值解包错误；CI #74 成功并装机，用户真机反馈抽屉未铺满全屏等，由 build 75 重做。
- build 74 = 修 build 73 CI 编译错（annotations：`ContentView.swift:74:52: type '(profileID: UUID, sessionID: String)' cannot conform to 'Collection'`）：`handleProfileIDsChange` 中 `if case .remote(let id) = activeChat` 只绑定一个名字，实际得到的是双关联值元组；改为 `if case .remote(let profileID, _) = activeChat, !ids.contains(profileID)`。仅 `ContentView.swift` + `project.yml` + 本 README 变化。
- build 73 = 修 build 72 CI 类型检查超时（annotations：`ContentView.swift:97:20 the compiler is unable to type-check this expression in reasonable time`）：`onChange(scenePhase)`、`onChange(selectedSource)`、`onChange(registry.profiles.map(\.id))` 三个闭包从 `body` 提取为 `handleScenePhaseChange` / `handleSelectedSourceChange` / `handleProfileIDsChange` 及 `refreshSelectedRemoteAfterForeground` 辅助方法，行为不变；仅 `ContentView.swift` + `project.yml` + 本 README 变化。
- build 72 = 修 build 71 CI 两处编译错（annotations）：`ContentView.swift:996` 分叉会话后仍调用旧无参 `onOpenChat()` → 改为 `onOpenChat(child)`；`ContentView.swift:70` `onRetryRemote` 内联闭包类型检查超时 → 提取 `retrySelectedRemote()` 方法并传入 `{ retrySelectedRemote() }`，行为不变；仅 `ContentView.swift` + `project.yml` + 本 README 变化。
- build 71 = 修 build 70 CI 编译失败（annotations：`cannot find type 'SidebarDeletePrompt'/'SidebarNotice'/'PendingSessionMenuAction' in scope` 及级联类型推断错误）：重写 `ContentView.swift` 时误删文件顶部的三个 private 辅助类型，现按 build 69 原文恢复，行为不变；仅 `ContentView.swift` + `project.yml` + 本 README 变化。
- build 70 = 已推送 `b6453f6`，CI #70 编译失败（`PendingSessionMenuAction`/`SidebarDeletePrompt`/`SidebarNotice` 丢失，由 build 71 修）：新增 `HarnessMobile/Root/{HMRootTypes,HMRootHeader,HMRootContent,HMHalfDrawerContainer,HMRootLastChatStore}.swift`；修改 `ContentView.swift`（半页根壳/启动恢复/前导按钮开抽屉/胶囊去设备切换）、`RemoteConnectionsView.swift`（延迟最近 3 次滚动平均、`ConnectionRegistry.rename/remove(profileID:)`、线路/配对页提升 internal）、`RemoteConversationStore.swift`（`RemoteChatView.onOpenDrawer`、移除设备切换菜单与交互式返回）；`HMDrawerOverlay` 旧文件保留但不挂载。
- build 69 = 已推送 `70719ab`，CI #69 成功并产出 IPA，**用户真机确认“#69 没问题了”**（保留为四 Tab 旧布局的安全回退基线）：删除 build 68 本机/远程占位首页，恢复真实根页与工作区能力（添加工作区、每工作区 `+` 新建、折叠/计数、全局已置顶、搜索、全部真实动作）、恢复标准 push/pop；`HMDrawerOverlay` 不再挂载但保留左上对齐/裁剪修复。
- build 68 = 修 build 67 CI 的两处 Swift 编译错（按 GitHub Actions annotations）：`HMDrawerSnapshotCache.save` 先声明 `var all: [String: [HMDrawerSnapshotEntry]]` 再 `if let` 合并旧缓存，消除 guard-else 作用域/`all` 解析错；`ContentView.swift` 的 `ChatRoute` 由 private 改 internal，使 `LocalRootView` 的 `@Binding var path: [ChatRoute]` 合法。CI #68 编译/打包/上传成功并产出 IPA；真机发现抽屉左侧残片，由 69 修。
- build 67 = M2 第一包原型：新增 `SessionDrawer` 模型/轻量 scope 缓存/单行/本机动作协调器/唯一 overlay，接入本机与远程根及远程会话抽屉入口；远程仅解析真实 `pinned`、`pendingInteraction`、`running`，不画本地伪置顶、蓝色未读或远程写动作/新建。保留本机现有真实动作与正文搜索、远程归档恢复与电脑管理。CI 编译失败由 68 修。
- build 66 = M1 平台基线：仅将 XcodeGen `project.yml` 的 `deploymentTarget.iOS` 升到 26.0（不钉 27）；保留现有 iOS 18/26 availability fallback 与 warning，不混 M2、不用私有 API。CI #66 编译/打包/上传成功并产出 IPA；**用户真机确认“没问题”，M1 验证通过**。
- build 65 = 修 build 64 CI 唯一 Swift 独占访问编译错：远程工具步骤追加前先读 `order` 并构造局部 record/entry，再单独 append，行为不变。CI #65 成功并产出 IPA。
- build 64 = 修 build 63 CI 三处 Swift 编译错：远程 store 补等价 `officialToolResultText`；思考正文改用实际组件 `HMMarkdownText`；官方过程组排序拆成显式类型循环/排序，解除 `OfficialProcessPresentation.swift:726` 类型检查超时。官方过程规则不变。
- build 63 = 修 build 62 CI 编译错：新增官方图标 `Assets.xcassets` 后，assetcatalog 要求名为 `AppIcon` 的图标集；补充不透明 1024×1024 AppIcon（深色底、终端提示符与青蓝点缀）及单尺寸 universal Contents.json。build 62 的官方过程/终态逻辑无改动。
- build 62 = 官方过程语义对齐 + 远程结束态根治：去掉自创“执行过程 · N 步”汇总卡，按官方 DSH 源码重做轮次头（已完成/用时、已停止、处理失败、深度求索中）、过程组归纳、思考/工具/重试独立行、内联详情、失败原因/max-tokens 提示与官方图标资产；本机历史/实时和远程历史/实时映射，远程历史缺字段处明确降级；权威历史终态集合过滤重连 opening `live-steps` 缓存，修复完成后仍显示运行中；会话显示升级为官方四档并迁移旧设置，手机默认标准且折叠后仅最终回答。
- build 61 = build 60 真机反馈与统计补齐：远程标题胶囊对齐本机两行（模式 · 模型／正在生成）；`turn/end` 权威收口并忽略同轮迟到实时帧恢复运行态；文件卡移除必经详情页，卡片放大并直接预览/分享/更多，自动查询状态、下载校验后 QuickLook/系统分享；远程接入 `/session/stats` 复用本机用量条与明细；用量详细/简洁支持统一或本机/远程分开。
- build 60 = 修 build 59 CI 编译错：`ArtifactFiles.swift` 补 `import QuickLook` 使 `.quickLookPreview` 可用；`resolveLocalFileURL` 调用补 `path:` 标签；静态检查工具白名单加入 iOS 系统框架 `QuickLook`。功能与 59 相同。
- build 59 = 完整批次：模型供应商配置补齐（显示名称、上下文窗口/最大输出、官方 `llm/discoverModels`、schema 思考档位与 API 参数值、保存顺序）；标题胶囊内纯 Tab 切换手机/电脑、远程 `…` 菜单；会话显示支持统一/本机与远程分开；本机＋远程轮次导航（搜索、连续补页、滚动定位）；本机/远程统一过程摘要、步骤列表与步骤详情（历史+实时、远程按需详情）；产物文件卡（本机预览/分享/复制路径，远程按需查询状态、直连分片下载并 E2EE 解密到手机后预览/分享）。**无本地 Swift 编译，CI 与真机表现待验收。**
- build 58 = build 57 的编译修复：`ChatView.timelineStart` 增加 `guard` 后补显式 `return`，修复 CI 报错 `missing return in getter expected to return 'Int'`。
- build 57 = 远程体验与统一历史补齐：远程草稿提升到 App 根级内存存储（返回/切 Tab 恢复）；远程聊天隐藏底部 Tab，本机/远程顶栏加纯 Tab 快捷切换（不改变两边导航栈，切回远程聊天增量刷新保留老页与位置）；本机键盘拉起后左缘右滑返回恢复；远程历史改为 Anywhere 式顶部下拉松手一次一页（独立翻页游标、空页不误判到头、server `hasMore=false` 才显示已到最早、锚回原首条；iOS17 按钮回退）；远程侧栏改为「工作区 / 已归档」两枚互斥胶囊；统一时间线补回工具调用/思考步骤、只读图片、结构化系统行与未知块兜底；`resync-required final:true` 只重连不重建。
- build 56 = **M2a 远程可对话首版**：统一 `ChatView` 里的远程会话支持发送文本、停止生成、SSE v2 实时流（`/session/stream`）、重连退避、`resync-required` 回退权威快照、乐观消息 + `clientMessageId` 幂等 + `/session/delivery` 不确定结果核对 + 失败恢复草稿 + 403 降级只读。
- 之前关键节点：build 49 修完 5 条真机 UI/行为反馈（用户确认没问题）；build 52/53 抽取 `ConversationStoreProtocol` 并把 `ChatView` 等泛型化（CI 编译错由 53 修，用户真机确认本机回归正常）；build 54 远程只读接入统一 `ChatView`（`RemoteConversationStore` 只读版，真机可用，但暴露“更早消息加载卡住”）；build 55 修为连续翻页 drain；build 56 重写 `RemoteConversationStore` 加入发送/停止/SSE，并保留 55 的修复；build 57 以独立游标显式单页替代 55 的 drain。
- **本机回归正常**（build 53 真机确认）。**build 54 真机确认**统一 ChatView 远程只读页可显示、无闪退。
- **仍缺（后续）**：语音、远程 Agent 权限/团队切换、目标/待办/统计、队列/插话、远程 `/session/search`、真实未读/已读、Compact/真实会话导出、APNs 后台推送尚未接；远程模型切换（`session/models` + `session/select-model`）和远程新建会话（`session/new`）已在 build 79 接入；远程非图片文件附件已在 build 95 接入；远程审批/提问交互已在 build 96 接入；媒体列表基于已加载消息中的图片/文件/链接（不额外全量索引服务端；build 94 起远程历史图片会真实加载并缓存，未加载/不可用时诚实占位）；会话信息中未读/压缩/分享只保留占位，本机删除走真实回收站，远程无删除/回收站端点故隐藏；远程写动作（置顶/重命名/分叉/归档/取消归档/工作区重命名/加目录/删除）已在 build 78 按真实插件端点与权限门控接入；斜杠命令只提示不显示输出；旧 `RemoteHistoryView/Store` 暂留回退。
- 未提交的 ESM 模拟器 WIP（`nodejs-project/patches/plugins/ios-runtime/{node-cli,node-worker-harness}.mjs`、`nodejs-project/tests/node-esm.test.mjs`）**永久不推**，不要混入任何提交。

## 最近版本

| build | 提交 | 内容 | 状态 |
|---|---|---|---|
| 107 | 本次提交 | 旧容器路径自愈（Node `container-path-repair.mjs` + `main.mjs` 启动前调用 + Swift 当前容器守卫 + 8 用例回归）＋ 7 项 UI/首屏体验修复：轮次导航跳第 1 轮（有界 focus 窗口/重试/跟随守卫）、OpenCode 同款 `variableBlur` 顶部渐进模糊（`HMHeaderBlurView.swift`）、首屏草稿页+冷启动直接恢复（`LocalNavigationResult`/代次/`openFollow(expectedGeneration:)`/提交同步）、拖动收起键盘、运行状态独立行、根页转圈前移 | 本次推送；check.py（160 Swift）/三套 replay/Node 回归 8/8/diff check/敏感扫描通过；独立审查 reviewer-1..7 通过（含 reviewer-5 四轮复审）；Windows 未编译；CI #107/真机待验收 |
| 106 | `2f5f1db` | 可维护性第八批（最后一批）：`Root/HMRootContent.swift` 1,260 行拆为 2 文件 1,262 行：Root/HMRootContent 276 + Root/HMRootRemoteWorkspaceList 986；零行为变化，仅 1 处 private→internal；至此全仓 159 Swift 无 >1,200 行文件 | 已推送（2f5f1db）；check.py（159 Swift）/verify_pure_move v2/两套 replay/diff check（含 staged EOF）/敏感扫描通过；独立审查 reviewer-8 PASS 无 P0/P1/P2；CI #106 编译通过（2026-12-30 08:30 CST）；真机待验收 |
| 105 | `ee59cee` | 可维护性第七批：`ProvidersView.swift` 1,427 行纯移动拆为 5 文件 1,431 行：ProvidersView 264 / OfficialDeepSeekEditorView 151 / ProviderEditorView 361 / FetchModelsView 264 / ModelConfigView 391；零行为变化，仅 1 处顶层类型 private→internal | 已推送（ee59cee）；check.py（158 Swift）/verify_pure_move v2/两套 replay/diff check（含 staged EOF）/敏感扫描通过；独立审查 reviewer-7 PASS 无 P0/P1/P2；CI #105 编译通过（夜间轮询 attempt 1，2026-12-30 08:01 CST）；真机待验收 |
| 104 | `4e3056e` | 可维护性第六批：`ContentView.swift` 2,100 行纯移动拆为 4 文件 2,110 行：ContentView 589 / ChatDetailView 537 / LocalSidebarPage 833 / HMRootUtility 151；零行为变化，仅 2 处顶层类型 private→internal；其余私有辅助类型随 LocalSidebarPage 同文件 | 已推送（4e3056e）；check.py（154 Swift）/verify_pure_move v2/两套 replay/diff check（含 staged EOF）/敏感扫描通过；独立审查 reviewer-6 PASS 无 P0/P1/P2；CI #104 编译通过（夜间轮询 attempt 2，2026-12-30 07:41 CST；attempt 1 排队超时由 auto-retry 自动重跑）；真机待验收 |
| 103 | `c5a2283` | 可维护性第五批：`AIHubDirectClient.swift` 2,435 行纯移动拆为 12 文件 2,486 行（最大 547）：AIHubDirectClient 32 / AIHubDirectModels 117 / AIHubDirectError 193 / +Pairing 140 / +Request 228 / +Read 63 / +Write 170 / +Directory 190 / +Messaging 326 / +TransportSupport 343 / +Stream 137 / +FileTransfer 547；零行为变化，29 处 private→internal（含 AIHubServerFailure） | 已推送（c5a2283）；check.py（151 Swift）/verify_pure_move v2/两套 replay/diff check（含 staged EOF）/敏感扫描通过；独立审查 reviewer-5 PASS 无 P0/P1/P2；CI #103 编译通过（夜间轮询 attempt 3，2026-12-30 07:00 CST；attempt 1/2 排队超时由 auto-retry 自动重跑）；真机待验收 |
| 102 | `2651c69` | 可维护性第四批：`RemoteConnectionsView.swift` 3,322 行纯移动拆为 11 文件 3,354 行（最大 588）：RemoteConnectionModels 416 / RemoteConnectionState 568 + WriteActions 588 + Directory 188 / ConnectionRegistry 175 / RemoteConnectionsView 127 / AIHubPairingSheet 400 / AIHubQRScannerScreen 85 / RemoteConnectionDetailView 520 / RemoteSessionRowView 62 / RemoteNetworkLinesSheet 225；零行为变化，32 处可见性放宽；`check.py` 暴露规则加固（嵌套 private 类型 + 多行签名） | 已推送（2651c69）；check.py（140 Swift）/verify_pure_move v2/两套 replay/diff check（含 staged EOF）/敏感扫描通过；独立审查 reviewer-4 首轮 1 个 P0 → 修复后复审 PASS 无 P0/P1/P2；CI #102 编译通过（夜间轮询，2026-12-30 06:08 CST）；真机待验收 |
| 101 | `7f2b5e3` | 可维护性第三批：`ChatView.swift` 4,353 行纯移动拆为主文件 356 行 + 5 个 `extension ChatView` 文件（126–1,013 行）+ `ChatTimelineSupport.swift` 448 行 + 6 个独立视图文件（113–432 行），共 13 文件 4,427 行均 <1,200；零行为变化，86 处 private→internal；`@State` 等存储属性留主类 | 已推送（7f2b5e3）；check.py（130 Swift）/verify_pure_move v2/两套 replay/diff check/敏感扫描通过；独立审查 reviewer-3 PASS 无 P0/P1/P2；CI #101 编译通过（夜间轮询，2026-12-30 05:35 CST）；真机待验收 |
| 100 | `4320cd6` | 可维护性第二批：`ChatStore.swift` 5,335 行纯移动拆为主文件 166 行 + `ChatModels.swift` 531 行（39 个顶层模型）+ 13 个职责 extension（191–562 行），共 15 文件 5,472 行均 <1,200；零行为变化，128 处可见性放宽；`check.py` 升级（严格 import、任意修饰符顺序、跨文件 private 写入、顶层 private 类型暴露）+ 新增 `verify_pure_move.py` | 已推送（4320cd6）；check.py（118 Swift）/verify_pure_move v2/两套 replay/diff check/敏感扫描通过；独立审查 reviewer-2 首轮 3 组 P0 → 修复后复审 PASS；CI #100 编译通过（用户告知）；真机待验收 |
| 99 | `9b17803` | 可维护性第一批：`RemoteConversationStore.swift` 5,881 行纯移动拆为主文件 284 行 + 8 个职责 extension（398–922 行）+ `RemoteChatView.swift` 706 行，共 10 文件 5,967 行均 <1,200；零行为变化，仅 197 处可见性放宽 | 已推送（9b17803）；check.py（104 Swift）/两套 replay/diff check/敏感扫描通过；独立审查 kimi-k3.2-flash PASS；CI #99 编译通过（用户告知）；真机用机正常、UI 问题清单待拆完后处理 |
| 98 | `cbdd014` | 修 #97 编译错：ChatView 实时活动块条件改用 `snapshot.messages.last`（ChatMessage）判断 role/activityGroup，不再把 UUID 当消息；同步 README 架构段 | 已推送；check.py（95 Swift）/两套 replay/diff check 通过；Windows 未编译；CI #98/真机结果未回传 |
| 97 | `4d8ca36` | 修 #96 两处 Swift 编译错：ApprovalInfo 新字段改 `var` 使 memberwise init 接收；ChatLoadOlderTrigger 调用调整 `load`/`lead` 参数顺序 | 已推送；**CI #97 build 失败**（`ChatView.swift:929` UUID 误用 role/activityGroup），由 build 98 修；真机待验收 |
| 96 | `81f14e6` | 远程审批/提问交互（SSE approval/question 请求/结算、approval/question respond、官方字段审批卡/问题 Sheet、真实错误保留卡、在途令牌防换卡串写、CUA 选项限制）；修复 #95 ChatView for-where 编译错 | 已推送；**CI #96 build 失败**（ApprovalInfo 默认 let 不进 memberwise init、ChatLoadOlderTrigger 参数顺序），由 build 97 修；真机待验收 |
| 95 | `342f4e7` | 官方过程/运行状态对齐（隐藏降级说明、过程组卡、标题精简、60 帧鱼尾、官方蓝色+扫光）；每轮收口 footer/复制；上下文压缩单行 marker+摘要 sheet；远程非图片文件附件（收件箱上传+`@路径`）；顶部遮罩纯 canvas smoothstep；长会话双向窗口化/渲染快照/单次锚点补偿 + 远程缓存/增量历史/flow 版本/跳转批量暂存 | 已推送；**CI #95 build 失败**（`ChatView.swift:345` for-where 可选绑定），由 build 96 修；真机待验收 |
| 94 | `bbe9ea7` | 远程历史图片真实加载/磁盘缓存（64MB 上限）/媒体页缩略图；画廊与单图预览按 OpenCode 默认查看器重做（黑底、控件隐藏+单击切换、左上 50pt 关闭、居中真实文件名、右下 48pt 胶囊保存/分享 44×44、下滑缩放淡出、解码缓存/saveToken） | 已推送；CI/真机待验收 |
| 93 | `ee9427f` | 助手输出无头像全宽、去自建输入占位/光标；聊天流去文件卡片；远程 75ms 合并刷新；实时思考详情叠加/节流刷新/防无限转圈；官方 DSH 文案与状态保留 | 已推送；CI/真机待验收 |
| 92 | `e739ad4` | 远程图片附件发送：能力位拆图片/文件；`AIHubDirectClient` 增加 v2 分片 upload 与带图 `session/send`（≤1.5MB 内联/大图 uploadId）；远程草稿 text+images、乐观/回声/历史本地像素缓存、上传取消与失败/不确定恢复；远程 `+` 打开图片入口 | 已推送；CI/真机待验收 |
| 91 | `9276ae9` | 会话主体排版：`HMChatMetrics` 令牌；用户气泡 `HMUserBubbleLayout` 78% 尾对齐/短文本收缩；Markdown 17pt/4.5 行距/标题 22·20·18/代码 15pt 等宽；时间线 16/20 节奏；过程卡外层 14/内层 10 与 4/8/12 间距 | 已推送；CI/真机结果未回传 |
| 90 | `7ca9ecd` | 配对页右滑补手势桥接；键盘改标准 UIKit 容器单层 frame 动画 + 共享曲线同步统计条；顶部 `.ultraThinMaterial`+wash 覆盖状态栏到胶囊（safeTop+64）；输入栏 OpenCode 式单排↔两排 morph、模型 chip、远程 +/语音诚实占位、单层玻璃与图标尺寸对齐 | 已推送；CI #90 成功；用户真机测试通过 |
| 89 | `e6489d6` | 修 build 88 CI 编译错：`ChatView` 调用参数顺序改回 `onOpenModePanel`/`onOpenPermissionPanel` → `topContentInset` → `jumpMessageID`；功能不变，build 号 89 | 已推送；CI/真机结果未回传 |
| 88 | `dd9bab6` | 真机反馈：根 hosting controller `safeAreaRegions=.container` 排除键盘避让 + 抽屉/内容宿主 `.container`/`sizingOptions=[]`、移除双算 padding、统计条恢复贴底；权限 Picker 统一 22×22 图标盒/固定列；远程模型卡接入 `agentTeam.enabled` + `session/team-mode` 真实团队开关；本机/远程聊天页 header 叠层合并为同一页（topContentInset 56 + 顶部渐变）；扩展/设置/添加远程电脑统一右侧推入整页、右滑向右退出 | 已推送；**CI #88 编译失败**（`ChatView` 参数顺序错误），由 build 89 修 |
| 87 | `8b8f92f` | 修 build 86 CI 唯一编译错：`HMSheetRowFill` 改为 `ShapeStyle`（`resolve(in:)` 动态浅/深色与高对比度），可直接用于 `.background(_:in:)`；功能不变，build 号 87 | 已推送；真机反馈由 build 88 修 |
| 86 | `2670c96` | build 85 真机 4 项 + 轮次导航编号：抽屉/聊天独立 UIHostingController（safeAreaRegions=[] + 环境注入）修键盘顶页与输入栏间距；会话信息卡 Agent 权限移到模型上方、移除默认权限；权限/模型卡统一原生底部 sheet、自适应高度、同宽同行胶囊同字号图标；远程 Agent 权限命令桥接 + SSE/门控/时间线过滤；轮次导航按完整大纲 1-based 显示轮号 | 已推送；**CI #86 编译失败**（`HMSheetRowFill` 需 conform `ShapeStyle`），由 build 87 修 |
| 85 | `15d5c7f` | build 84 真机 7 项：回退 `HMDrawerHost`，根 ZStack 柔性 `Color.clear` + `.ignoresSafeArea(.all, edges:.all)`、App 根再加 keyboard ignore；会话信息 Sheet 改原生 sheet 表面；回补 Agent 权限/默认权限两行 + 玻璃 PermissionPicker（危险值二次确认，真实 setPermission/setDefaultPermission）；根页延迟 ≤80 绿 / 80–200 橙 / >200 红；本机行 运行中/启动中/异常；底部 `plus`→`desktopcomputer` | 已推送；CI #85 编译通过；真机反馈 4 项由 86 修 |
| 84 | `08c8759` | build 83 真机 4 项 + 会话卡片对齐 OpenCode：`HMDrawerHost` 键盘隔离（85 回退）；标题 `layoutPriority(1)`+`fixedSize`；会话信息 Sheet 原生玻璃卡 + 自适应 detent + 排版对齐；底部五键 48pt/22pt | 已推送；CI #84 编译通过；真机反馈 7 项由 85 修 |
| 83 | `403133e` | 修 build 82 CI 唯一编译错：`RemoteConversationStore` 新增 internal 只读 `remoteMediaSnapshot`（`SessionMediaSnapshot(remoteHistoryItems: history.items)`），`RemoteChatView.remoteSessionInfoModel` 改用 `store.remoteMediaSnapshot`；行为不变 | 已推送；CI #83 编译通过；真机反馈 4 项由 84 修 |
| 82 | `cb2d2f6` | 扩展/设置全屏页左缘右滑交互返回；根页搜索键盘隔离+聊天输入键盘恢复；会话信息固定紧凑半屏真玻璃；媒体 Sheet 按 OpenCode 重做（布局切换/三 Tab/真实图片·文件·链接/尾注）；切换会话先挂载后关抽屉；菜单去 `…`、远程新建会话无残留绿条、成功提示 4s 自动消失；本机工作区菜单补齐（真实 rename/delete + 添加目录能力说明）；远程新建工作区专用流程 + 空远程工作区显示 | 已推送；CI #82 编译失败（`history` 不在作用域），由 83 修 |
| 81 | `3b44c98` | 修 build 80 CI：`RemoteConversationStore.remoteStatePublisher` 对 `remoteStateProvider?()` 结果再解包一层；行为不变 | 已推送并编译通过；真机反馈由 82 修 |
| 80 | `4b36834` | 无官方 Key/无模型不再阻塞启动：isReady 照常就绪、清空陈旧模型、根页配置引导直达模型与供应商、配置后自动恢复；保留真实握手失败诊断/重试 | 已推送；CI #80 编译失败（可选 provider 未解包），由 81 修 |
| 79 | `04e5d3c` | 键盘不顶抽屉、左下真融合胶囊、冷启动首滑轻量化；远程去可见 `…` 回归长按 + 工作区 `+` 真实新建会话；会话信息改紧凑半高玻璃卡（占位/模型切换/媒体/任务提醒/本机删除）；SideStore 本机连接错误显示/重试/诊断 | 已推送并编译通过；真机反馈无 Key 卡启动由 80 修 |
| 78 | `21b5757` | 根页方案 1 布局与 16pt 外轨、右滑常驻遮罩修复灰闪、本地标签与置顶工作区、远程真实写动作与权限错误/`fresh=1` 刷新、会话信息 Sheet、本地任务通知与设置 | 已推送并编译通过；真机反馈由 79 修 |
| 77 | `75de658` | build 76 真机反馈修复：滑动持久 progress/回落弹簧/单次 snap、键盘不顶页面、玻璃搜索 morph+无 placeholder+玻璃滑杆、底部两枚 50pt 图标圆、归档回原工作区+远端按 workspaces 分组、长按归档/取消归档与远程只读菜单、文件夹折叠箭头 | 已推送；CI #77/真机待验收 |
| 76 | `bcd9fb1` | 修 build 75 CI：`HMRootContent.swift` 文件级 `remoteArchivedNotices` 补 `@MainActor`（访问 main-actor 隔离的 archived 提示/错误/成功属性）；行为不变 | 已推送；CI #76 成功并装机，真机反馈由 77 修 |
| 75 | `9e1b2f9` | 抽屉全屏/层级倒置（会话卡片上层右移+圆角变暗、根页下层缩放）、1:1 跟手+`.snap` 触感+统一弹簧动画、三态归档筛选、长按归档/取消归档、18pt 运行环、根页字号比例与头部对齐（本机/远程返回 44pt 圆）、扩展/设置左侧返回、搜索不换行 | 已推送；CI #75 编译失败（`remoteArchivedNotices` 非 main actor），由 76 修 |
| 74 | `abf26aa` | 修 build 73 CI：`handleProfileIDsChange` 正确解包 `activeChat` 双关联值 `(profileID, sessionID)`；行为不变 | 已推送，CI #74 成功并装机；真机反馈由 75 修 |
| 73 | `583b7e2` | 修 build 72 CI：`scenePhase`/`selectedSource`/`profiles` 的 onChange 闭包提取为辅助方法，解除 `ContentView.swift:97` 类型检查超时；行为不变 | 已推送，CI #73 编译失败（`activeChat` 解包错误），由 74 修 |
| 72 | `e0ae501` | 修 build 71 CI：`onOpenChat(child)` 参数补齐；`onRetryRemote` 闭包提取为 `retrySelectedRemote()`；行为不变 | 已推送，CI #72 类型检查超时（ContentView.swift:97），由 73 修 |
| 71 | `89c9624` | 修 build 70 CI 编译错：恢复 `ContentView.swift` 顶部被误删的 `SidebarDeletePrompt`/`SidebarNotice`/`PendingSessionMenuAction` 三个 private 辅助类型，行为不变 | 已推送，CI #71 编译失败（`onOpenChat()` 缺参、内联闭包超时），由 72 修 |
| 70 | `b6453f6` | OpenCode 式半页抽屉覆盖在真实会话页上 + 启动恢复上次会话；取消底部 Tab；顶部双按钮胶囊（新建工作区/配对电脑）；本机完整工作区/归档、远程只读与归档恢复；底部仅扩展/设置；真实延迟滚动平均；胶囊去设备切换；未读不造假 | 已推送，CI #70 编译失败（缺失三个辅助类型），由 71 修 |
| 69 | `70719ab` | 真机返工：删除本机/远程占位首页，恢复真实根页与工作区能力、标准返回；保留 overlay 残片修复但不再挂载 | 已推送，CI #69 成功并产出 IPA；用户真机确认“#69 没问题了” |
| 68 | `1c06a01` | 修 build 67 CI：`HMDrawerSnapshotCache.save` 作用域/类型、`ChatRoute` 访问级别；行为不变 | 已推送，CI 编译成功并产出 IPA；真机发现抽屉残片由 69 修 |
| 67 | `927abc7` | M2 第一包：唯一共享会话抽屉、Pinned→Recents、真实状态/搜索、缓存首帧、本机原生动作；远程不造写入口 | 已推送，CI 两处编译错由 68 修 |
| 66 | `7257520` | M1 平台基线：最低部署目标升 iOS 26.0（不钉 27），不混 UI/协议/后端 | 已推送，CI 编译/打包/上传成功并产出 IPA；真机确认通过 |
| 65 | `5cd1001` | 修 build 64 CI：拆开 `officialLiveTimeline` append 与参数重读，消除 Swift exclusivity violation | 已推送，CI 编译成功、IPA 已产出 |
| 64 | `5ed5c1f` | 修 build 63 CI：补 `officialToolResultText`、思考用 `HMMarkdownText`、拆显式排序消除类型检查超时 | 已推送，CI 独占访问错由 65 修 |
| 63 | `aec710f` | 修 build 62 CI：补 1024×1024 AppIcon 及 appiconset，解决新增 Assets.xcassets 后缺少 AppIcon 的编译错 | 已推送，CI 编译错由 64 修 |
| 62 | `3ac1af3` | 官方四级过程显示、重试/工具/思考行与官方图标；权威历史终态对账；官方四档会话显示设置 | 已推送，CI 缺 AppIcon 由 63 修 |
| 61 | `af80787` | 远程胶囊/结束态/文件卡直接操作 + 远程用量条与作用域 | 已推送，真机验证文件卡/胶囊/统计；结束态仍有问题由 62 根治 |
| 60 | `45b89ea` | 修 build 59 CI 编译错：补 `QuickLook` import、补 `path:` 标签，检查器白名单加入 QuickLook | 已推送，CI 编译成功，真机测试发现 61 修复项 |
| 59 | `b7eca61` | 模型配置补齐、胶囊/菜单与设置作用域、两端轮次导航、统一过程摘要/步骤/详情、本机与远程直连文件卡；只借 LobsterAI 交互原则不搬其协议 | 已推送，CI 编译失败由 60 修 |
| 58 | `7c3687a` | 修 build 57 CI 编译错：`ChatView.timelineStart` 的 `guard` 后补显式 `return` | 已推送 |
| 57 | `f50f3a7` | 草稿跨页保留、隐藏 Tab + 快捷纯切换、键盘左滑返回、Anywhere 式显式单页翻页与锚点、历史工具/结构化富行、远程侧栏两胶囊、resync final 只重连 | 已推送，CI 编译失败由 58 修 |
| 56 | `61afcac` | M2a：远程文本发送/停止/SSE 实时流接入统一 ChatView；补回 `loadOlderHistory` 连续翻页；turn/end 错误改持久横幅 | 已推送，待 CI/真机 |
| 55 | `f506ecd` | 修远程统一视图“正在加载更早的消息…”永久卡住（远端历史页 drain） | 已推送 |
| 54 | `70089d5` | 远程只读接入统一 ChatView（`RemoteConversationStore` 只读版 + `RemoteChatView` 路由） | 已推送，真机测过（发现 55 的问题） |
| 53 | `b93b659` | 修泛型 ChatView 内 `static let` 编译错（`chatBottomAnchorID` 改实例计算属性） | 已推送，CI 通过，真机本机回归正常 |
| 52 | `d0278c8` | 新增 `ConversationStoreProtocol`（66 项），`ChatView` 及子视图泛型化 | 已推送（CI 失败由 53 修） |
| 51 | `1b017f8` | 修 `AIHubGzip` 把 `repeat` 作变量名的编译错（改 `repeatCount`） | 已推送 |
| 50 | `7c06408` | M2a 传输层：`sendMessage`/`stopSession`/`getDelivery`、`AIHubSessionStream`（SSE v2 解密）、`AIHubGzip` | 已推送（CI 失败由 51 修） |
| 49 | `04c128c` | 5 条真机反馈：删远程详情工具栏网络按钮；删线路页手填中转；删只读历史工具栏刷新；本机历史 429 错误不再复活（+×关闭）；本机 assistant 底栏恢复 build45 对齐 | 已推送，用户确认 5 条修复没问题 |
| 48 | `aa7d78d` | 远程历史滚动 bug 修复；`AgentBackend` 状态层第一刀；活动折叠对齐设置；自建 relay + Cloudflare 兜底 + `connection-info` 刷新地址 | 已推送，真机反馈→49 |
| 46/47 | `2018302` / `f529ee3` | 统一聊天展示层第一批；远程线路延迟/选线；只读历史折叠对齐；CI 修复 | 已推送 |

更早版本（≤45：远程 M1a/M1b/M1c、本机 bash/Node 执行层、搜索插件五引擎、UI 基线等）不再在 README 展开，细节见 `git log` 与 `HANDOFF.md`。

## 目录

```
├── project.yml                              XcodeGen 工程（iOS 26.0，SWIFT_VERSION 5.0，CURRENT_PROJECT_VERSION 以它为准）
├── HarnessMobile/                           SwiftUI 前端（160 个 Swift 文件；build 67 新增 SessionDrawer，build 78 新增本地元数据/标签/任务通知/会话信息，build 79 新增媒体/本机连接诊断，build 82 新增 RemoteAddWorkspaceSheet，build 86 新增 RemotePermissionSupport，build 99 将 RemoteConversationStore 拆为主文件 + 8 个职责 extension + RemoteChatView.swift，build 100 将 ChatStore 拆为主文件 + ChatModels.swift + 13 个职责 extension，build 101 将 ChatView 拆为主文件 + 5 个职责 extension + ChatTimelineSupport.swift + 6 个独立视图文件，build 102 将 RemoteConnectionsView 拆为模型/状态/注册表/视图 11 个文件，build 103 将 AIHubDirectClient 拆为模型/错误/主类 + 9 个职责 extension 共 12 个文件，build 104 将 ContentView 拆为根视图/聊天详情/本机侧栏/根级弹层 4 个文件，build 105 将 ProvidersView 拆为 5 个视图文件，build 106 将 Root/HMRootContent 拆为 HMRootContent + HMRootRemoteWorkspaceList 2 个文件，build 107 新增 HMHeaderBlurView.swift 共 160 个文件）
│   ├── SessionDrawer/                       安静会话行/动作模型/缓存/overlay 组件；本机根页复用其行与动作，overlay 保留但当前不挂载
│   ├── ContentView.swift（build 104 起 4 文件）  根视图 ContentView + ChatDetailView.swift（聊天详情/标题胶囊浮层/会话信息 Sheet）+ LocalSidebarPage.swift（本机侧边栏：工作区与会话、会话删除）+ HMRootUtility.swift（HMRootAddWorkspacePresentation/HMRootUtilitySheet/RootProvidersPage/HMRootUtilityOverlay）
│   ├── ChatView.swift                       build 101 起：统一泛型 ChatView<Store: ConversationStoreProtocol> 主文件（存储属性/body）+ 5 个职责 extension（+Timeline/+HistoryJump/+EmptyState/+Composer/+SlashCommands）+ ChatTimelineSupport.swift + GoalBarView/TodoPanelView/SessionStatsBar/MessageBubble/ApprovalSheet/QuestionSheet 独立视图文件
│   ├── ChatStore.swift / ChatModels.swift / ChatStore+*.swift   本机 DSH 官方 API 状态机 ConversationStore（build 100 起：主类核心 + 39 个顶层模型在 ChatModels.swift + 13 个职责 extension：Lifecycle/DraftSend/History/ProcessTimeline/ProcessIngest/Events/StatsPermission/Providers/WebSearch/Sessions/SessionDelete/TrashArchive/Workspaces）
│   ├── ConversationStoreProtocol.swift      统一聊天状态协议 @MainActor ObservableObject（含 build 57 翻页/富行差异项）
│   ├── AgentBackend.swift                   BackendKind / AgentCapabilities（localDSH、aiHubReadOnly、aiHubWritable）/ AgentBackend 协议 / LocalDSHBackend
│   ├── RemoteConversationStore.swift        远程统一 store 主类（build 99 起：存储属性/嵌套类型/init/@Published 核心）+ 8 个同类型职责 extension 文件（+Lifecycle/+ModelsPermissions/+HistoryTimeline/+ProcessTimeline/+ActivityProcess/+SendDraft/+SSE/+Attachments，纯移动拆分）
│   ├── RemoteChatView.swift                 build 99 从 RemoteConversationStore.swift 移出的统一远程聊天页包装（含会话信息 Sheet/真实动作）
│   ├── RemoteChatDraftStore.swift           远程会话共享草稿（App 根持有、仅内存、profile+session 隔离）
│   ├── RemoteHistoryPagingViews.swift       远程顶部更早历史状态栏 + iOS18 下拉松手单页触发器
│   ├── ConversationUIModel.swift / ConversationRows.swift   协议无关统一行模型与共享视图组件
│   ├── LocalChatUIMapper.swift / RemoteHistoryUIMapper.swift  本机/旧只读远程行 → 统一行的映射
│   ├── ChatTimelineWindow.swift             时间线窗口/视口/滚动跟随/顶部加载触发器（Fish Pocket 参考重写）
│   ├── ChatHeaderPanels.swift / ModelPanelView.swift / CommandPaletteView.swift / StatsOverlayView.swift / ComposerAttachmentSheet.swift / HMPresetDisplay.swift / PermissionPickerView.swift
│   ├── ImagePreviewView.swift / ImageAttachment.swift / RecentScreenshotCoordinator.swift / CameraPicker.swift / HMDocumentPicker.swift
│   ├── AIHubCrypto.swift                    AI Hub v2 E2EE：HKDF、AES-256-GCM、AAD（down/sse/params）、canonical/HMAC、upBody
│   ├── AIHubDirectClient.swift（build 103 起 12 文件）  AI Hub 直连：AIHubDirectClient.swift（主类：baseURL/paired/session/clockOffsetMs + static 常量 + init）+ AIHubDirectModels.swift（6 个模型类型）+ AIHubDirectError.swift + AIHubDirectClient+{Pairing,Request,Read,Write,Directory,Messaging,TransportSupport,Stream,FileTransfer}.swift（配对/E2EE 请求/只读/写/目录/上传发送/传输辅助/SSE/文件下载）
│   ├── AIHubSessionStream.swift             /session/stream SSE 逐帧客户端：URLSessionDataDelegate、data 帧 frameSeq、v2 解密、取消清理
│   ├── AIHubGzip.swift                      纯 Foundation RFC1952 gzip/DEFLATE 解压（z:"g"；当前不协商压缩）
│   ├── AIHubPairingInvite.swift / AIHubQRScannerView.swift  dshpair:// 解析（lan/direct/ipv6/cloudflare/relay 候选）、AVFoundation 扫码
│   ├── RemoteConnectionsView.swift（build 102 起 11 文件）  远程档案/配对/线路：RemoteConnectionModels.swift（10 个模型）+ RemoteConnectionState.swift（主类：存储属性/嵌套类型/核心）+ RemoteConnectionState+WriteActions.swift + RemoteConnectionState+Directory.swift + ConnectionRegistry.swift + RemoteConnectionsView.swift（视图 + private RemoteProfileRow）+ AIHubPairingSheet.swift + AIHubQRScannerScreen.swift + RemoteConnectionDetailView.swift + RemoteSessionRowView.swift + RemoteNetworkLinesSheet.swift
│   ├── RemoteAddWorkspaceSheet.swift        build 82 远程专用新建工作区：远程目录根/逐层浏览/新建文件夹/登记工作区/可选重命名，不触碰本机 ConversationStore
│   ├── SessionInfoSheet.swift               build 78/82 统一会话信息卡（固定紧凑半屏真玻璃、六图标、模型/媒体/任务提醒/本机回收站）
│   ├── SessionMediaSheet.swift              build 79/82 会话媒体 Sheet（自绘顶栏与布局切换、媒体/文件/链接三 Tab、真实已加载图片/文件/链接、尾注）
│   ├── RemoteNetworkLines.swift             RemoteNetworkLineKind / 延迟探测状态 / 自动|手动模式
│   ├── RemoteHistoryModels.swift            远程历史解析/合并/折叠展示模型（旧只读页与 RemoteHistoryStore 仍用）
│   ├── RemoteHistoryStore.swift / RemoteHistoryView.swift / RemoteHistoryRowViews.swift   旧只读实现（保留回退，新入口已不走）
│   ├── ProvidersView.swift（build 105 起 5 文件：ProvidersView.swift + OfficialDeepSeekEditorView.swift + ProviderEditorView.swift + FetchModelsView.swift + ModelConfigView.swift） / SettingsView.swift / SettingsDetailPages.swift / SettingsComponents.swift / SettingsTeaRoomPage.swift / AppSettings.swift
│   ├── ExtensionsView.swift / WebSearchSettingsView.swift / WebSearchEngineSpecs.swift    扩展 Tab：手机内置五引擎网页搜索与获取
│   ├── Theme.swift / SidebarComponents.swift / MarkdownView.swift / WorkbenchView.swift / AddWorkspaceView.swift / HMSolidActionSheet.swift / InteractivePopGesture.swift / NodeHost.swift / WebEngine.swift / KeychainStore.swift / Diagnostics.swift 等
├── nodejs-project/                          内嵌 Node 引擎与 iOS 兼容层（官方 @deepseek-ai/dsh 0.3.0-rc.4 + dsh-web-search-free 1.11.1 + 自研 patches）
│   ├── main.mjs / package.json              runCli --profile web --patch patches/web-ios.yml；registerHooks；ensureWebSearchFreeProfilePatch；small-icu SafeSegmenter；清理旧 agent2api
│   ├── patches/web-ios.yml                  官方 web overlay：chat 默认、tool-web、listener-recovery、session-delete、自研 bash/sandbox
│   ├── patches/ensure-web-search-free-profile-patch.mjs   幂等写 profile cordis.patch.yml
│   └── patches/plugins/ios-runtime/         shell.mjs、network-policy.mjs、curl-tools.mjs、tea-room-tools.mjs、git-tools.mjs、sqlite-tools.mjs、rg-tools.mjs、official.mjs（node-cli/node-worker-harness 为未提交 WIP）
├── docs/ui-baseline.md                      UI Baseline v1（冻结）
├── docs/aihub-direct-architecture.md        AI Hub 直连 + 统一聊天架构设计稿
├── docs/fixtures/aihub-e2ee-vectors.json    上游 MIT 协议测试向量
├── nodejs-project/tests/aihub-remote-contract.md / web-search-free-mobile.md 等  协议/插件契约与测试
├── tools/dev_checks/check.py                本地静态审查（非编译器；含跨文件 private / 非法 import / private 类型暴露规则（顶层+嵌套、多行签名）；跑完删 __pycache__）
├── tools/dev_checks/verify_pure_move.py     纯移动拆分等价校验（--base/--original/--result；多重集 + 顺序子序列 + import/extension 校验）
└── .github/workflows/ios-unsigned.yml       CI：NodeMobile → npm install(ios/arm64) → check.py → XcodeGen → xcodebuild unsigned IPA
```

`HarnessMobile.xcodeproj`、`Info.plist`、`vendor/`、`nodejs-project/node_modules/`、`_ref/`、`HANDOFF.md` 不入库。

## 构建与本地检查

- CI `build-HarnessMobile`：下载 `digidem/nodejs-mobile` `v24.24.0-0` → `npm install --omit=dev --os=ios --cpu=arm64 --ignore-scripts` → `python3 tools/dev_checks/check.py` → xcodegen → Xcode Release iphoneos 无签名打包 unsigned IPA（artifact `HarnessMobile-ipa`、`build-log`；xcodebuild error 转 annotations）。侧载用 LiveContainer / SideStore。
- 本地（Windows 无 Xcode/swiftc）：只能 `check.py` 静态审查与 `git diff --check`；Swift 编译错误须等 CI，用户告知失败后取 check-run annotations。

```powershell
$repo='G:\IOS\Harness Mobile'
& 'C:\Users\Administrator\.dsh\dsh-runtimes\dsh-primary-runtime\dependencies\python\python.exe' "$repo\tools\dev_checks\check.py" --root $repo
Remove-Item "$repo\tools\dev_checks\__pycache__" -Recurse -Force -ErrorAction SilentlyContinue
```

- 推送前：逐行审 diff → `check.py` PASS → `git diff --check` → secret scan 0 → `git add -- <明确文件>`（绝不带入 ESM WIP）→ commit → SSH 443 推送（见 `HANDOFF.md` §6）→ `ls-remote` 核对远端 SHA → `git update-ref refs/remotes/origin/main <sha>`。**只有用户明确说“推送”才 commit/push；一次授权一次。**
- 本机引擎运行数据在 App 沙盒 `Application Support/harness-mobile/`：`node-host.json`（含一次性 launch token，勿外传）、`engine.log`、`home/.dsh/`、`workspace/`、`workspaces/<uuid>/`、`tmp/` 等。

## 架构要点

- **本机**：`NodeHost` 后台启动 `nodejs-project/main.mjs` → 官方 DSH web profile（launchUrl 认证）→ `WebEngineClient` 走 `POST /api/<method>` 与 `/api/remote.mux` WebSocket；`ConversationStore` 驱动 `ChatView`。
- **统一聊天**：`ChatView<Store: ConversationStoreProtocol>` 只认协议（状态只读属性 + 草稿/发送/停止/审批/提问/模型/预设/团队/目标/分页/新建工作区及 build 57 翻页/富行差异项）；本机 `ConversationStore` 扩展遵循；远程 `RemoteConversationStore` 实现同一协议。视图差异用 `AgentCapabilities`：`.localDSH` 全开；`.aiHubWritable` 现含 `canSend/canStop/supportsComposerAttachments/supportsFileAttachments/canRespondApproval/canRespondQuestion`（模型/权限/团队按远程能力另门控）；`.aiHubReadOnly` 全关。`ContentView.ChatDetailView`、工作台/设置/侧栏/会话管理仍用具体本机 `ConversationStore`。
- **远程连接**：`RemoteConnectionsView` 管理档案（UserDefaults 非敏感信息 + Keychain 凭据）；线路只来自电脑下发（配对二维码 + `/connection-info`）：lan/direct/ipv6/自建 relay/Cloudflare；自动模式直连优先、不可达走 relay/Cloudflare、直连恢复切回（25ms 防抖）；手动模式固定；**不做**第三方厂商线路、手机手填中转、裸 TCP、Tailcat/P2P。
- **远程会话（build 97 现状）**：`RemoteChatView` → `RemoteConversationStore`：`RemoteHistoryStore` 首屏取 `limit=50&thin=1` 权威页；更早历史由用户顶部下拉松手/按钮显式一次一页（`limit=50`，独立 `nextOlderBeforeSeq`，仅严格前进的 `page.oldestSeq` 推进，server `hasMore=false` 才到头；空页/无可见新增不等于到头；游标停滞报可重试错误）；翻页不改 `streamCursor/lastSeq`。SSE `/session/stream` 实时流（`AIHubSessionStream` 逐帧解 v2 AES-GCM、`AIHubE2EE.sseAAD`，重连重新计数）；发送 `POST /session/send`（文本/图片/文件附件，幂等 `clientMessageId`）；不确定结果 `GET /session/delivery` 核对；停止 `POST /session/stop`（等 `turn/end`）；403 降级只读并恢复草稿；断线退避重连；`session/resync-required` 回退权威快照，`final:true` 只重连不重建。历史项全部进入统一时间线：纯正文/富行/结构化系统行；已接实时工具活动与思考、远程图片与历史图片缓存/画廊、非图片文件附件、审批/提问、模型选择、Agent 权限/团队、工作区/会话写动作、轮次导航、长会话窗口化；历史缓存快照/增量、flow 版本、`jumpToTurn` 批量暂存。仍未接：远程真实未读/已读、远程目标/待办统计、远程 `/session/searchStream`、队列/插话、远程回收站/删除（仅归档）、Compact/导出、APNs/后台推送、语音、本机提问卡 UI。
- **协议事实**：详见 `HANDOFF.md` §4 与 `nodejs-project/tests/aihub-remote-contract.md`（以 HANDOFF 的最新核对结论为准：SSE 明文是裸事件、无 `session/event` 外壳；心跳加密帧也占 frameSeq；send/stop 需 `input` 仅 full 档；400 业务错误是 v2 加密信封；`/session/messages` 为权威快照）。
- **本机执行层**：`nodejs-project/patches/plugins/ios-runtime/` 自研 bash/沙箱/网络策略/只读 curl/茶话间 FileBrowser/离线 git/sqlite3(rg 等)，默认拒绝网络，显式授权策略；历史验证见 HANDOFF-archive.md。
- **搜索**：手机内置 `dsh-web-search-free@1.11.1`，五引擎优先级 tinyfish → keenable → anysearch → baidu → searxng；密钥只存本机 DSH profile 插件配置，不进仓库/日志。

## 命名

| 项 | 值 |
|---|---|
| 显示名 | Harness Mobile |
| Target / Scheme | HarnessMobile |
| Bundle ID | com.lemon1203.harnessmobile |
| URL Scheme | harnessmobile |
| 版本 | MARKETING_VERSION `1.0.0`；CURRENT_PROJECT_VERSION 以 `project.yml` 为准（当前 build 107：旧容器路径自愈 + 7 项 UI/首屏体验修复；CI/真机待验收） |

## 产品定位与固定分工（长期约束）

- **纯自用、不上架、不分发**；长期项目，按完整里程碑交付，不把半成品丢给用户一轮轮试。
- **一套聊天 UI 同时服务本机与远程**：最终只有统一状态协议 + 泛型 `ChatView`，差异封装在 backend 与 `capabilities`；不维护两套聊天界面。旧的 `RemoteHistoryView/Store` 仅作过渡回退。
- **远程只连自己的电脑与自定义网络**：局域网/手填直连/IPv6/自建 relay/Cloudflare；电脑端只跑官方 DSH Desktop + `dsh-mobile-plugin`；不用第三方中转、不做第三方厂商线路。
- **固定团队**：`lead`（产品经理/技术负责人：需求范围、架构与参考选择、派活、审 diff、集成、版本号、推送、文档；不越权写业务代码）+ `frontend-ios`（唯一前端，`HarnessMobile/**`）+ `backend-ios`（唯一后端，`nodejs-project/**`）。禁止新建/唤醒其它队友；429 时给原席位续做，不加人。
- **协作方式**：用户提需求/优先级/真机现象；lead 先讨论方案再派活，每批说明“改什么、怎么验、怎么反馈”；**只修 bug 也要推进主线**；**攒完整批次再推**，用户明确“推送”才 commit/push（一次授权一次）；不修改用户的模型/路由/profile 配置。
- **参考先行**：DSH 官方实装源码是协议、过程/工具/重试语义的唯一标准；OpenCode Mobile 官方手机端是整体手机体验第一参考；LobsterAI 补产物/权限/异步状态，Happy 补 E2EE relay/通知/模型+effort，Clawket 只学管理台思路且不复制 AGPL 代码，ColliePWA 补待处理/快捷回复，Fish Pocket 仅补 iOS 原生细节；Apple HIG 用于原生与无障碍。`docs/ui-baseline.md` 是 build 35 历史冻结稿，M2 以 HANDOFF §R/§7 与最新用户决策为准。
- **证据分级**：严格区分【真机确认】【本地验证】【待验证/推断】；`check.py` 通过≠编译/真机通过。更多细节（完整构建历史、协议、坑、下一步）见本地 `HANDOFF.md`。
