# AGENTS.md

## 项目一句话
自用 iOS App（iOS 26+、SwiftUI、XcodeGen）：本机内嵌 Node 跑官方 DSH web profile，或通过 AI Hub（E2EE v2）直连远程电脑 DSH；SwiftUI 前端在 `HarnessMobile/`，内嵌 Node 引擎与 iOS 补丁在 `nodejs-project/`。

## 唯一状态事实源
- 本地 `HANDOFF.md`（gitignored，永不提交）是唯一当前状态事实源：新会话**先读本文件**，再按需要读 `HANDOFF.md`；build 号、CI 结果、任务进度、模型路由以它为准，不要写进本文件或凭记忆假设。
- 公开变更历史看 `README.md`；`docs/ui-baseline.md`、`docs/aihub-direct-architecture.md` 是历史稿，非当前事实。

## Codex 上游硬规则（长期有效，强制）
- 完整细则、截图判定原文与本项目落地约束见 **`docs/codex-subagent-rules.md`**；上游原文：`G:\IOS\codex-subagent-home\AGENTS.md`（DSH `CODEX_HOME` 须保留同步副本 `node_modules/.codex-subagent-home/AGENTS.md`）。
- **合格门槛**：同一会话完成真实端到端任务（改代码+跑测试/验证），至少 **2 轮用户交互 + 15 轮有效历史助手消息**，并有系统指令、有效工具声明、实际工具调用及配对结果；**不同请求的历史轮数不能相加**，不凑轮数；短会话/未通过会降低通过率。小核查走内部 `workbuddygjb/deepseek-v4.1-flash` 或 Kimi（`trae`），**不要开 Codex 短会话/短 ping**。
- **六条红线**：同会话完成开发+验证；多 Agent 分工不重叠、不重复派题；不压缩上下文/不中途换模型；用合规客户端（Codex CLI 等，Responses 用 `/v1/responses`，停用 `codex-auto-review`、审批按上游设 `approvals_reviewer = "user"`）；严禁在提示词/输出/日志/测试/交接中泄露 token、Key、私钥与私有代码；临近上限先交接、**绝不点质量页的「撤回」**。
- **交接线（85%）**：当前单会话上限 GPT 140 调用 / 130 助手轮 / 400K 输入（Gemini 140/140/1M）；85% 预警为 GPT **119 调用 / 111 助手轮 / 340K 输入**（Gemini 119/119/850K）。到线先收尾到可编译/可定位状态，按 `HANDOFF.md` 五节写明并停下提醒用户开新会话；如果收到 `X-Pirten-Handoff-Status: rotate_required` 立即换新会话。
- **本项目 DSH 限制**：`subagent_codex` 是一次性隔离线程，**不能 resume**；DSH 侧只能事前把任务做大做完整，已产生的短会话无法补轮数；Codex 客户端里还能打开的原会话可回同一会话继续真实任务。并发上限以用户最新明确值为准（2027-01-02 最近为 **4**；此前曾为 2）。不重复派题；网关/token 只存在于隔离 `CODEX_HOME/config.toml`，不打印、不提交。
- `HANDOFF.md` 保持**现状卡**，不写流水账；历史流水归档 `HANDOFF-archive.md`。交接必须覆盖上游五节：当前目标与验收、已完成改动、已运行验证/真实结果、未完成与下一步第一条指令、关键约束与排雷结论。

## 本地门禁命令（仓库根目录执行）
```powershell
$py   = 'C:\Users\Administrator\.dsh\dsh-runtimes\dsh-primary-runtime\dependencies\python\python.exe'
$node = 'C:\Users\Administrator\.dsh\dsh-runtimes\dsh-primary-runtime\dependencies\node\bin\node.exe'
& $py -B tools/dev_checks/check.py --root . --node $node   # 静态审查（Swift/JS/JSON/YAML）；静态 PASS ≠ 编译通过
& $py -B HarnessMobile/DevChecks/official_process_replay.py
& $py -B HarnessMobile/DevChecks/remote_terminal_replay.py
& $py -B HarnessMobile/DevChecks/timeline_window_replay.py
Push-Location nodejs-project; & $node tests/container-path-repair.test.mjs; Pop-Location  # 必须直跑
```
- Node 测试不要默认 `node --test`（Windows 沙箱 isolation spawn 会 EPERM），直接 `node <file>` 运行。
- 本地 replay 共 **14 套**（`HarnessMobile/DevChecks/*_replay.py`；`timeline_stability_replay.py` 在 build 140 随倒置时间线重写，覆盖 flipped UITableView 几何与翻转变换、automaticDimension、无高度缓存/无强制 `layoutIfNeeded`、`canApplySnapshot` 保守钟控、分页/下拉/跳转坐标、VoiceOver 分页、禁直接 `tableView.reconfigureRows`/`reloadRows`（diffable 走 `snapshot.reconfigureItems`）与测试计数（build 143 起 20 文件 / 366 用例，build 145 起 367 用例）等源码不变量与数值镜像，**48 checks**，build 142 起该脚本只覆盖 fallback 的 141 flipped UIKit 路径；`native_timeline_replay.py` 覆盖原生固定高度时间线源码契约，现 **130 checks**（build 146 增历史加载连续 pump/共享 8 页预算/透明历史栏+VO/armed 原地切换/busy 不记空页（deferredByStoreBusy）/footer 重排/滑块视觉等；build 145 增 oldestVisibleMessageID/messageIDsBefore/currentHistoryTarget/控制器 `didCommitStructuralUpdate()` 提交回调、无 3 秒轮询与 `historyCommitWaitTask`、多图展开换行；build 143/144 增消息列 16pt gutter/760 居中、缓存忽略 topGap/historyBar 32、存活行高度不变、手动重试、冻结 topGap、precomputed refresh、提交确认与空页 250ms 兜底等检查））。build 141 起强制约束：**使用 `UITableViewDiffableDataSource` 时禁止直接调用 `reconfigureRows(at:)`/`reloadRows`**（会触发 `NSAssertionHandler` 崩溃），必须经 `snapshot.reconfigureItems` 提交（该约束仍适用于 fallback 的 141 路径）。
- 跑完清理临时自检脚本与 `__pycache__`；Windows 无 `swiftc`/Xcode，Swift 真编译靠 CI 与独立审查。

## 命名与文件约定
- `Type.swift` 放主类型；同类型 extension 按职责拆为 `Type+Area.swift`（如 `ChatStore+DraftSend.swift`）；拆出的独立视图/表单一律 `XxxView.swift`；共享 UI 类型用 `HM` 前缀。
- **不新增 >1,200 行文件**（目标 <1,200 硬上限）；巨型 `@ViewBuilder` 必须拆成小 `@ViewBuilder` 子函数或普通函数，避免编译器类型检查超时与 opaque `some View` 多语句漏 `return`。
- 新增/改名/拆分/删除文件时，同一批同步 `docs/source-map.md` 与 `README.md` 目录段。

## UI 冻结规范
- 冻结规范：`docs/ui-unification-audit.md` **v1.15**。聊天页/根页/设置页结构、控件位置顺序、文案模板、样式以规范为准。
- 本机/远程差异只能由 `AgentCapabilities` / 权限位 / 连接态门控；禁止按 `isRemote` 随手分叉，禁止假按钮/假数据；新功能走规范槽位 + 能力位并同步升规范版本（v1.x）。

## 测试目标
- `HarnessMobileTests` 为 **unhosted** `bundle.unit-test`：被测纯逻辑 Swift 直接编入测试 bundle，不依赖 app target、不链 NodeMobile、不启动 app/NodeHost，**不打包进 app**。
- 计划、用例与「30 个被测源文件闭包（20 个测试文件 / 367 用例）」清单见 `docs/xctest-plan.md`；新增被测文件须同步 `project.yml` 的 `HarnessMobileTests.sources` 与该文档。CI 独立 `test` job 跑 `xcodebuild test -scheme HarnessMobileTests`。build 136 起默认时间线为 UIKit 列表（`ChatView+UIKitTimeline.swift` 等）；**build 140 起改为 flipped UITableView**（table `scaleY:-1` + cell `contentView` 反翻转 + `automaticDimension` 自撑高，含未推送 build 139 的崩溃回退/止血），无跨 cell 高度缓存与 `preferredLayoutAttributesFitting`、SwiftUI 更新/布局回调内禁止强制 `layoutIfNeeded`、配置与外部命令经 `main.async` 移出 SwiftUI 栈，防止 iOS 27 `_updateVisibleCellsNow` 递归崩溃；**build 141** 修正 140 在 diffable dataSource 上直接 `reconfigureRows` 导致的真机启动即崩（P0）；**build 142 起默认时间线改为原生 UIKit/TextKit 固定高度行**（`ChatView+NativeTimeline.swift` + `HMNative*`，`HMNativeTimelineFeature.isEnabled` 默认 true；`-legacyTimeline`/`-legacyUIKitTimeline`/`-legacyNativeTimeline` 回退到 141 flipped UIKit 或 legacy SwiftUI；固定/预计算高度、直接 `UITableViewDataSource`、无 automaticDimension、行级增量与 section 复用、流式揭示只改显形不改行高；`HMNativeTableControllerTests` 为模拟器 UIKit 行为测试）；**build 143** 在原生路径修消息列对齐（`contentColumn` 16pt gutter + 760 居中）、历史连续加载（滚动中纯旧页即时插入；消息行缓存忽略 topGap、historyBar loading 32、`scrollInsertKeepsSurvivorHeights` 保存活行高度；`makeSingleRow` 传 frozenTopGap、`applyRows` 将 `precomputedLayouts.keys` 并入 refresh）、分页握手与手动重试（`PendingHistoryOutcome`/`historyLoadSerial`、`reportHistoryLoadOutcome`、`canManualLoadOlder`），无新增源/测试文件，测试 20 文件 367 用例（`HMNativeRowLayoutTests` 新增 `testContentColumnIncludesGutterAndCentersReadableWidth`）；**build 144** 把 Host 分页握手改为“最旧可见消息变老 + 提交确认”：`PendingHistoryOutcome{serial,sessionKey,loaded,oldestBefore,targetOldest}`、`lastBuiltOldestMessageID`、`historyCommitWaitTask`（每 50ms 查 `listController.rows` 含 `targetOldest`，最多 3s，命中/到时按新增收口，真正提交后才 `finishHistoryLoadOutcome(addedRows:true)` 释放加载锁；流式新行/状态行不误判；真·空页保留 250ms 兜底重排；`tearDown`/切会话/`finish` 取消），其余 143 项保留；已知未修 P2：错误栏较高时锚点可能落 historyBar、本地末页移除 historyBar 会 reload、极旧积压行补丁可能覆盖新结构、>2000pt 段落切块未做；运行时拖动/惯性/握手无自动化测试；**build 145** 加固 Host 分页握手（`oldestVisibleMessageID` 取代 `visibleRowCount`；`messageIDsBefore` + `currentHistoryTarget` 排除流式新行/状态行/旧消息折叠删除误判；控制器 `didCommitStructuralUpdate()` 提交回调，真正提交后才释放锁，删 3 秒轮询与 `historyCommitWaitTask`；目标被淘汰先重选同页新增行；首次历史消息不触发 `makeSingleRow`；`applyRows` 清被覆盖补丁/并入 `mergedRefreshRowIDs`/清旧 precomputed；dragging/decelerating 要求 `policy.mode == .browsing`；`resetHistoryLoad()` 聚合清理；`newIDs == previousIDs` 且 `pendingStructural != nil` 走 `.replace`）并修用户多图展开换行（`for (col, _) in row.enumerated()`，`HMNativeRowLayoutTests` 新增 `testExpandedUserImageGridWrapsEveryThreeItemsInsideBubbleWidth`，526/16，测试 20 文件 367 用例）；**build 146**（已推 main `605d130`）修历史加载“段落感/滑一会断”：远程 older 分页 limit 50→100（jump batch 仍 50）；本机 session/page turnWindow minMessages 50→80、minTurns 2→4（maxMessages 500 不变）；`HMChatTimelinePolicy` prefetchLookaheadScreens 2.8→6.0、prefetchMinInterval 0.35→0.2s、每手势共享最多 8 页预算；连续补页（有可见新增也按剩余跑道补，拖动/惯性/静止均可）、空页真实记账（1.2s 退避/连续 2 空页暂停）；Host/TableController/+Scrolling 连续 pump、单飞、共享预算、混合流式更新中优先安全历史纯插入（isolatedHistoryInsert）、pendingStructural.waitsForIdle、overscroll 回合法范围首帧重试提交、高错误栏不作阅读锚、自动加载 spinner 延迟 250ms、历史栏透明态保持 32pt；远程空闲态改 .transparentPlaceholder（armed/error/end 保留）、拖动中 applyPullArmedPresentation 同高原地切换 armed；新增 ConversationStoreProtocol.isOlderHistoryStoreBusy（默认 isLoadingOlderHistory；远程含 olderLoadInFlight||history.isLoadingOlder||history.isLoading||history.isRefreshing，本机含 isLoadingOlderHistory||!pendingBusySends.isEmpty||busySendInFlight），HostInput 用 live 闭包，busy/refresh/取消取代不记空页（deferredByStoreBusy）、busy 后 0.25s 再评估；VoiceOver 透明占位/armed/button 激活即加载、error 重试、armed label「加载更早的消息」+ button trait（视觉仍「松开加载更早的消息」胶囊）；工具输出 TextKit 单次排版判断实际截断（26 行短文本/自动换行溢出），截断显示“全屏查看”，保留 1800 字前缀/24 行预览（HMNativeFullTextViewController）；HMNativeRowChromeViews footer 按实际 bounds 重算复制/用量/时间垂直居中（修 height=0 致时间标签 y 为负）；EffortStardustSlider 轨道 6→16pt 粗胶囊、thumb 改白色 28pt 圆形按钮（去掉倾斜/渐变胶囊），不加 Codex ∞ Persistent 按钮（上游是持续模式，不是档位）；UI 规范升 v1.15。计数：`project.yml`=146；App 212 文件 / 81,084 行（最大 `HMNativeTimelineTableController` 1197 <1200、`MarkdownView` 1158；Host 1185、+Scrolling 812、RowSystemViews 874、ChatView+NativeTimeline 533、ConversationStoreProtocol 233、RemoteConversationStore+HistoryTimeline 798、Policy 589、TimelineModelMapper 795、EffortStardustSlider 323、OfficialFlowMapper 608、RowChromeViews 749、RemoteHistoryStore 677、ChatStore+History 436）；测试 20 文件 / 7,078 行 / 367 用例（PolicyTests 819/47、RowLayoutTests 526/16、GeometryTests 476/13、TableControllerTests 769/9），闭包仍 30；replay 14 套：native 1074 行/130 checks、timeline_stability 1125/48、queue_actions 506/90（已同步 146/367/212/81,084/1074/130）；本地门禁通过（check.py 232 Swift PASS、14/14 replay PASS），Windows 无 swiftc，CI/Swift 真编译与真机验收待完成。未进 146（deferred/build 147+）：远程丢稿/残文补丁与本地回前台重连补丁复核出 P0/P1，已存 HANDOFF-patches/，不混入 146；已知 P2：错误栏锚点、本地末页 reload、>2000pt 切块等（见 build 145 风险）；运行时拖动/惯性/握手仍无自动化测试。**build 147（当前候选，未提交/未推送）**：远程丢稿/残文返修（`Submission`/`BusyClaim`、`ReplyWindow`/`sealedReplies`、R1/R2/R3 收口）、本机回前台重连/发送态（`PromptScope`/`LocalPrompt`/`LocalRun`/`StreamAttempt`/审批 accepted 跨重连/忙发追加消费/waiting 无证据空闲回滚/旧轮与旧忙发隔离/openFollow 有界）、流式揭示前缀贴底（方案 B：`revealedPrefixHeight`/`lineFragments`/`revealFollowInset`/`effectiveBottomOffsetY`/`Metrics.followBottomOffsetY`，行高与 `applyReveal` 不变，初始/切会话 reset 时序修正）、历史预取 6→10 屏。`project.yml`=147；App 212 文件 / 83,111 行；测试 20 文件 / 7,265 行 / 367 用例；replay native 1186/130、timeline_stability 1126/48、queue_actions 506/90；本地门禁通过，Windows 无 swiftc 未本地编译，CI/真机待完成。`ChatTimelineWindow.swift` 与 `ChatTimelineWindowTests.swift` 为 `-legacyTimeline` 回退暂留，下一批清理。

## WIP 永不提交清单（4 项）
1. `nodejs-project/patches/plugins/ios-runtime/node-cli.mjs` — **已跟踪文件的本地修改**
2. `nodejs-project/patches/plugins/ios-runtime/node-worker-harness.mjs` — **已跟踪文件的本地修改**
3. `nodejs-project/tests/node-esm.test.mjs` — 未跟踪（已在 `.gitignore`）
4. `build60-file-share-test.md` — 未跟踪（已在 `.gitignore`）
- 前两个已被 git 跟踪，`.gitignore` 对它们无效：只在本地保留修改，**不要**暂存、提交或 `checkout` 还原，也不要对 git index 做任何操作（如 `update-index --assume-unchanged`）。

## 提交 / 推送纪律与参考目录
- 提交与推送须 **lead 明确授权**（只有用户明确说「推送/发布」才 commit+push，一次授权一次）；实现席位默认禁 `git add/commit/push`。
- 获准提交时用**白名单暂存**（`git add -- <明确文件>`），不 `git add .`；绝不提交 `HANDOFF.md`、`HANDOFF-archive.md` 与上述 4 项 WIP。
- `_ref/` 为本地参考工程（gitignored），**只读勿改**。
