# AGENTS.md

## 项目一句话
自用 iOS App（iOS 26+、SwiftUI、XcodeGen）：本机内嵌 Node 跑官方 DSH web profile，或通过 AI Hub（E2EE v2）直连远程电脑 DSH；SwiftUI 前端在 `HarnessMobile/`，内嵌 Node 引擎与 iOS 补丁在 `nodejs-project/`。

## 唯一状态事实源
- 本地 `HANDOFF.md`（gitignored，永不提交）是唯一当前状态事实源：新会话**先读 §0**，再按需要读 §1–§3；build 号、CI 结果、任务进度、模型路由以它为准，不要写进本文件或凭记忆假设。
- 公开变更历史看 `README.md`；`docs/ui-baseline.md`、`docs/aihub-direct-architecture.md` 是历史稿，非当前事实。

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
- 本地 replay 共 **14 套**（`HarnessMobile/DevChecks/*_replay.py`；`timeline_stability_replay.py` 在 build 140 随倒置时间线重写，覆盖 flipped UITableView 几何与翻转变换、automaticDimension、无高度缓存/无强制 `layoutIfNeeded`、`canApplySnapshot` 保守钟控、分页/下拉/跳转坐标、VoiceOver 分页、禁直接 `tableView.reconfigureRows`/`reloadRows`（diffable 走 `snapshot.reconfigureItems`）与测试计数（build 143 起 20 文件 / 366 用例，build 145 起 367 用例）等源码不变量与数值镜像，**48 checks**，build 142 起该脚本只覆盖 fallback 的 141 flipped UIKit 路径；`native_timeline_replay.py` 覆盖原生固定高度时间线源码契约，现 **112 checks**（build 145 增 oldestVisibleMessageID/messageIDsBefore/currentHistoryTarget/控制器 `didCommitStructuralUpdate()` 提交回调、无 3 秒轮询与 `historyCommitWaitTask`、多图展开换行；build 143/144 增消息列 16pt gutter/760 居中、缓存忽略 topGap/historyBar 32、存活行高度不变、手动重试、冻结 topGap、precomputed refresh、提交确认与空页 250ms 兜底等检查））。build 141 起强制约束：**使用 `UITableViewDiffableDataSource` 时禁止直接调用 `reconfigureRows(at:)`/`reloadRows`**（会触发 `NSAssertionHandler` 崩溃），必须经 `snapshot.reconfigureItems` 提交（该约束仍适用于 fallback 的 141 路径）。
- 跑完清理临时自检脚本与 `__pycache__`；Windows 无 `swiftc`/Xcode，Swift 真编译靠 CI 与独立审查。

## 命名与文件约定
- `Type.swift` 放主类型；同类型 extension 按职责拆为 `Type+Area.swift`（如 `ChatStore+DraftSend.swift`）；拆出的独立视图/表单一律 `XxxView.swift`；共享 UI 类型用 `HM` 前缀。
- **不新增 >1,200 行文件**（目标 <1,200 硬上限）；巨型 `@ViewBuilder` 必须拆成小 `@ViewBuilder` 子函数或普通函数，避免编译器类型检查超时与 opaque `some View` 多语句漏 `return`。
- 新增/改名/拆分/删除文件时，同一批同步 `docs/source-map.md` 与 `README.md` 目录段。

## UI 冻结规范
- 冻结规范：`docs/ui-unification-audit.md` **v1.14**。聊天页/根页/设置页结构、控件位置顺序、文案模板、样式以规范为准。
- 本机/远程差异只能由 `AgentCapabilities` / 权限位 / 连接态门控；禁止按 `isRemote` 随手分叉，禁止假按钮/假数据；新功能走规范槽位 + 能力位并同步升规范版本（v1.x）。

## 测试目标
- `HarnessMobileTests` 为 **unhosted** `bundle.unit-test`：被测纯逻辑 Swift 直接编入测试 bundle，不依赖 app target、不链 NodeMobile、不启动 app/NodeHost，**不打包进 app**。
- 计划、用例与「30 个被测源文件闭包（20 个测试文件 / 367 用例）」清单见 `docs/xctest-plan.md`；新增被测文件须同步 `project.yml` 的 `HarnessMobileTests.sources` 与该文档。CI 独立 `test` job 跑 `xcodebuild test -scheme HarnessMobileTests`。build 136 起默认时间线为 UIKit 列表（`ChatView+UIKitTimeline.swift` 等）；**build 140 起改为 flipped UITableView**（table `scaleY:-1` + cell `contentView` 反翻转 + `automaticDimension` 自撑高，含未推送 build 139 的崩溃回退/止血），无跨 cell 高度缓存与 `preferredLayoutAttributesFitting`、SwiftUI 更新/布局回调内禁止强制 `layoutIfNeeded`、配置与外部命令经 `main.async` 移出 SwiftUI 栈，防止 iOS 27 `_updateVisibleCellsNow` 递归崩溃；**build 141** 修正 140 在 diffable dataSource 上直接 `reconfigureRows` 导致的真机启动即崩（P0）；**build 142 起默认时间线改为原生 UIKit/TextKit 固定高度行**（`ChatView+NativeTimeline.swift` + `HMNative*`，`HMNativeTimelineFeature.isEnabled` 默认 true；`-legacyTimeline`/`-legacyUIKitTimeline`/`-legacyNativeTimeline` 回退到 141 flipped UIKit 或 legacy SwiftUI；固定/预计算高度、直接 `UITableViewDataSource`、无 automaticDimension、行级增量与 section 复用、流式揭示只改显形不改行高；`HMNativeTableControllerTests` 为模拟器 UIKit 行为测试）；**build 143** 在原生路径修消息列对齐（`contentColumn` 16pt gutter + 760 居中）、历史连续加载（滚动中纯旧页即时插入；消息行缓存忽略 topGap、historyBar loading 32、`scrollInsertKeepsSurvivorHeights` 保存活行高度；`makeSingleRow` 传 frozenTopGap、`applyRows` 将 `precomputedLayouts.keys` 并入 refresh）、分页握手与手动重试（`PendingHistoryOutcome`/`historyLoadSerial`、`reportHistoryLoadOutcome`、`canManualLoadOlder`），无新增源/测试文件，测试 20 文件 367 用例（`HMNativeRowLayoutTests` 新增 `testContentColumnIncludesGutterAndCentersReadableWidth`）；**build 144** 把 Host 分页握手改为“最旧可见消息变老 + 提交确认”：`PendingHistoryOutcome{serial,sessionKey,loaded,oldestBefore,targetOldest}`、`lastBuiltOldestMessageID`、`historyCommitWaitTask`（每 50ms 查 `listController.rows` 含 `targetOldest`，最多 3s，命中/到时按新增收口，真正提交后才 `finishHistoryLoadOutcome(addedRows:true)` 释放加载锁；流式新行/状态行不误判；真·空页保留 250ms 兜底重排；`tearDown`/切会话/`finish` 取消），其余 143 项保留；已知未修 P2：错误栏较高时锚点可能落 historyBar、本地末页移除 historyBar 会 reload、极旧积压行补丁可能覆盖新结构、>2000pt 段落切块未做；运行时拖动/惯性/握手无自动化测试；**build 145** 加固 Host 分页握手（`oldestVisibleMessageID` 取代 `visibleRowCount`；`messageIDsBefore` + `currentHistoryTarget` 排除流式新行/状态行/旧消息折叠删除误判；控制器 `didCommitStructuralUpdate()` 提交回调，真正提交后才释放锁，删 3 秒轮询与 `historyCommitWaitTask`；目标被淘汰先重选同页新增行；首次历史消息不触发 `makeSingleRow`；`applyRows` 清被覆盖补丁/并入 `mergedRefreshRowIDs`/清旧 precomputed；dragging/decelerating 要求 `policy.mode == .browsing`；`resetHistoryLoad()` 聚合清理；`newIDs == previousIDs` 且 `pendingStructural != nil` 走 `.replace`）并修用户多图展开换行（`for (col, _) in row.enumerated()`，`HMNativeRowLayoutTests` 新增 `testExpandedUserImageGridWrapsEveryThreeItemsInsideBubbleWidth`，526/16，测试 20 文件 367 用例）；已知未修 build 146 候选：P0 远程发送取消/失败期间已输入新草稿时旧原稿恢复被拒可能丢原稿；P1 远程停止残文无 seq、本机回前台重连历史 turn/end 置 false 停止按钮消失、长回复快速返回停在未揭示空白、工具输出 26 行截 24 行无查看全文按钮；P2 无基线/展开旧消息误判、远程富行首帧 footer 落定、错误栏锚点、本地末页 reload、极旧积压行补丁覆盖新结构、>2000pt 切块未做。`ChatTimelineWindow.swift` 与 `ChatTimelineWindowTests.swift` 为 `-legacyTimeline` 回退暂留，下一批清理。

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
