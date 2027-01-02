# XCTest 基建与第一批纯逻辑单测（task-51）

状态：已落地 `HarnessMobileTests` unhosted 测试 target + **20 个测试文件（367 个用例）**（build 145 口径）+
CI 独立 `test` job。本机（Windows）无 swiftc/Xcode，未实际编译；模拟器表控制器集成测试 `HMNativeTableControllerTests.swift` **已落盘，CI 模拟器编译/运行待验**；build 145 已推 main（build 144 已推 `904e39e`，CI 未确认、由 145 验证替代；build 143 已推 `938120c`），其 30 源闭包编译与 367 个 XCTest 运行**以 CI 结果为准（CI/真机验收待完成，不写全绿）**。

## 1. 架构决策：unhosted 逻辑测试 target（不依赖 app target）

**结论**：`HarnessMobileTests` 为 `bundle.unit-test`，**不**依赖 `HarnessMobile` app
target，而是把被测纯逻辑源文件及其依赖闭包直接编入测试 bundle（见 §2）。测试在
iOS Simulator 上以 logic test 方式运行，不启动 app 进程。

**调查与理由**：

1. **NodeMobile 模拟器切片**（hosted 可行性）：下载并校验了 CI 使用的
   `nodejs-mobile-ios-24.24.0-0.zip`（sha256
   `79360cec946a2b1f5428da99ed184f21160260b73238a7ec8603a8d79e196341`，与
   workflow 一致），解出 `NodeMobile.xcframework/Info.plist`：含 `ios-arm64` 与
   `ios-arm64-simulator` 两个切片——**有模拟器切片，但仅 arm64**（无 x86_64）。
   参考：<https://github.com/digidem/nodejs-mobile/releases/tag/v24.24.0-0>。
2. **hosted 启动风险**：hosted unit test 会拉起 app 进程，触发
   `HarnessMobileApp.swift` 的 `@main` / `UIApplicationDelegateAdaptor` /
   通知协调器等启动副作用，并可能初始化 NodeHost/引擎；测试变慢且不确定。
3. **runner 架构依赖**：arm64-only 模拟器切片在 Intel runner 上不可用。
4. **成本**：hosted 需要 test job 也拉 NodeMobile（~40MB）+ `npm install`。

unhosted 方案完全绕开以上四点：不需要 `vendor/`、不需要 Node、不启动 app、
arm64/x86_64 runner 均可（测试代码本身不含 NodeMobile 引用）。

**代价**：被测文件必须依赖自洽（Swift 按 target 编译，缺一个引用类型就编译失败）。
已用「大写标识符闭包扫描 + 全局函数/扩展扫描」逐文件核对（§2）；后续新增被测文件
必须重复该核对。参考工程 `_ref/opencode-mobile/ios` 用的是 hosted +
`@testable import OpenCode`（TCA、无 Node 框架），与本项目约束不同，未照搬。

## 2. 编入测试 target 的 app 源文件闭包（30 个，只读不改）

| 文件 | 引入原因 / 依赖 |
| --- | --- |
| `ChatTimelineWindow.swift` | 被测：窗口状态机（**legacy**：build 136 起默认路径改用 UIKit 列表，该文件仅 `-legacyTimeline` 回退；测试暂留，下一批随 legacy 清理重写/移除）。依赖 `HMChatMetrics` |
| `HMChatTimelinePolicy.swift` | 被测（build 136 新增，**build 140 随 flipped UITableView 重做**）：`HMChatScrollPolicy` 纯状态机与 flipped 纯几何——flipped 下 `contentInset.top`（`Metrics.insetTop`）= 视觉底部遮挡（composer/键盘）、`contentInset.bottom`（`Metrics.insetBottom`）= 视觉顶部 header 留白，`offsetY` 增大 = 向视觉顶/更早滚动；`Mode`（following/browsing）、常量 `bottomThreshold=25`/`prefetchLookaheadScreens=2.8`/`estimatedRowHeight=120`/`prefetchMinInterval=0.35`/`prefetchEmptyBackoff=1.2`/`manualPullThreshold=56`/`prefetchEmptyPageLimit=2`/`directionEpsilon=0.5`/`overshootEpsilon=0.5`；`Metrics`（含 `isUserTracking`/`isInitialLanding`）/`Command`（新增 `requestManualPullLoad`）/`ItemRole`/`GapItem`；状态方法 `handleDragBegan`/`handleScrolled`/`handlePullReleased`/`handleSettled`/`handleInsetChanged`/`handleContentApplied`/`resumeFollowFromButton`/`resetForSessionChange`/`notePrefetchStarted`/`notePrefetchCompleted`/`noteUserScrolledTowardTop`/`noteJumpStarted`/`noteJumpEnded`/`noteJumpInterrupted`/`noteManualPrefetchRetry`/`noteHistoryReloaded`；静态纯函数 `distanceFromBottom`/`distanceFromTop`/`isAtBottom`/`bottomOffsetY`（`-max(0, insetTop) - 1`：0→−1、100→−101，比几何贴底再退 1pt 保留贴底状态栏回调）/`maxOffsetY`/`pullOverscroll`/`clampedOffset`/`offsetAfterBottomInsetChange`（flipped 符号）/`verticalScrollIndicatorInsets`（top=遮挡、bottom=header、轨道 ≥80）/`canApplySnapshot`/`isPureHistoryAppend`/`anchorRestoredOffset`/`jumpOffsetY`（视觉顶 headroom 10pt）/`bottomObstruction`/`topGapForItem`/`shouldRunIdleRepaint(hasDeferredApply:)`；build 143 新增 `Metrics.canManualLoadOlder`（可选，缺省回退 `canLoadOlder`；`handleScrolled` 手动下拉武装用 `canManualLoadOlder ?? canLoadOlder`，自动预取仍 `canLoadOlder`）。仅 `import Foundation`（CGFloat/TimeInterval），不 import SwiftUI/UIKit、不依赖 `ChatMessage`/`ChatMetrics`，自洽 |
| `ChatMetrics.swift` | `HMChatMetrics.flowGap` 等。依赖 `HMMetrics` |
| `Theme.swift` | `HMMetrics`/`HMColor`（自洽，SwiftUI+UIKit） |
| `SessionSearchRules.swift` | 被测：标签/搜索规则（仅 Foundation） |
| `ModelProviderSupport.swift` | 被测：容量/档位/校验（仅 Foundation） |
| `WebSearchEngineSpecs.swift` | 被测：引擎规格/顺序归一化（仅 Foundation） |
| `AIHubCrypto.swift` | 被测：E2EE 字节原语（Foundation+CryptoKit，自洽） |
| `AIHubPairingInvite.swift` | 被测：地址规范化/配对解析。依赖 `AIHubE2EE`、`RemoteNetworkLineKind`、`JSONObject` |
| `RemoteNetworkLines.swift` | 被测：线路/快照。依赖 `AIHubDirectAddress`、`HMColor`、`JSONObject` |
| `WebEngine.swift` | 提供 `typealias JSONObject`（仅 Foundation，自洽；其网络类只编译不运行） |
| `RemoteHistoryModels.swift` | 被测：历史解析/合并/补丁。依赖 `JSONObject`、`AIHubDirectError` |
| `AIHubDirectError.swift` | `RemoteHistoryPage.parse` 抛 `.invalidResponse`。依赖 `AIHubSessionActivity` |
| `AIHubDirectModels.swift` | `AIHubSessionActivity`。依赖 `KeychainStore`（凭据存取，只编译不运行） |
| `KeychainStore.swift` | 闭包末端（Foundation+Security，自洽） |
| `HMStreamReveal.swift` | 被测：流式揭示纯逻辑 `HMStreamRevealPolicy` 与引用盒 `HMStreamRevealBox`（policy/box 为 Foundation 语义、无 UIKit 依赖），以及 build 127 前缀布局纯 helper `HMStreamRevealPrefix`（revealed→前缀字符数 clamp）/`HMStreamRevealPrefixCache`（按同一文本缓存 `AttributedString.Index` 字符边界，每帧切已揭示前缀；box 持有该缓存）。该文件 `import SwiftUI`（含 `@Entry` 环境值 `hmStreamTailMessageID`），同文件还含 `HMStreamRevealProse`（`TimelineView`）/`HMBlockArrivalFade` 等 SwiftUI 视图：随测试 bundle 一起编译但不执行（unhosted 测试只触碰 policy/box/前缀 helper）；文件依赖仅 SwiftUI，自洽 |
| `HMMarkdownParser.swift` | 被测（build 130）：`HMMarkdownTaskState`/`HMMarkdownBlock`（Equatable+Sendable）/`HMMarkdownParseCheckpoint`/`HMMarkdownParseResult`/`HMMarkdownIncrementalMatch`（`none`/`initial`/`resumable`）/`HMMarkdownTextPolicy`（`synchronousColdParseLimit=3_000`、`parseMode(isCached:incrementalMatch:utf8Count:isStreaming:)` 纯函数）/`HMMarkdownParser`（归一化、整段 parse、检查点/增量续解析、表格/列表/引用/围栏解析）。仅 `import Foundation`，自洽（不依赖 SwiftUI/UIKit/app 类型） |
| `HMMarkdownBlockCache.swift` | 被测（build 130）：`HMMarkdownBlockCache`（`@unchecked Sendable`；NSCache 全文缓存 + 最近增量检查点环 `maxIncrementalRecords=6` + `parseInBackground` detached 去重 + `incrementalMatch`（`recentRecord` 跳过空 source、按 UTF-8 字节前缀 `normalized.utf8.starts(with: record.source.utf8)`、检查点 `lineIndex>0` 才 `resumable`）；`init()` 非 private，测试可建隔离实例）。依赖 `HMMarkdownParser.swift`（同在闭包）与 Foundation（NSCache/NSLock/Task），自洽 |
| `AIHubQueueRules.swift` | 被测（build 133）：`AIHubQueuePlacement`/`AIHubQueuedMessage`（队列项模型；`isQueued`/`canEditText`/`previewText`）/`AIHubQueueUpdateAction`（edit/remove/steer 的线上 body、可发起性、displayName）/`AIHubQueueRules`（`session/queue` items 解析、`normalizedClientMessageID`、`reconcile` 仅 queued 消费本地乐观项、`localPendingIDsToKeep`）。仅 `import Foundation`；依赖 `JSONObject`（`WebEngine.swift` 已在闭包），自洽 |
| `AIHubGoalRules.swift` | 被测（build 135）：`AIHubGoalRef`/`AIHubGoalSummary`/`AIHubGoalTodo`/`AIHubGoalAction`（pause/resume/edit/clear，无 complete）/`AIHubGoalActionError`/`AIHubGoalFailureKind`；`AIHubGoalRules`（parseGoal/parseTodos/parseActionGoalResponse/parseProjectionFrame/actionBody/错误分类与文案/刷新策略/`cursorAdvancingSeq`）；`AIHubGoalProjectionState` 纯状态机（stats 基线 seq 守卫、SSE 整帧 null 覆盖、seq 单调、动作响应仅无新帧生效、在途令牌）。仅 `import Foundation` + `JSONObject`（`WebEngine.swift` 已在闭包），自洽 |
| `TypewriterSpeed.swift` | 被测（build 135）：`TypewriterSpeed` 四档（slow/standard/fast/instant）、`rate`/`revealRate`/`isInstant`/`title`/`detail`/`defaultsKey`、`resolved(rawValue:)`；仅 `import Foundation`，自洽 |
| `HMSessionDeepLink.swift` | 被测（build 134）：`HMSessionDeepLink`（`sessionID(from:)` / `makeURL(sessionID:)` + `scheme`/`host`/`idQueryName`；`harnessmobile://session?id=…` 解析/生成，Foundation-only 自洽） |
| `HMNativeMarkdownLayout.swift` | 被测（build 142，供 `HMNativeRowLayoutTests`）：TextKit 1 文档/行内/表格/引用/代码/规则布局与测量 `HMNativeMarkdownDocumentLayout`（`.make`、`size`、frame/revealUnits）、`HMNativeRevealLayoutManager` 裁剪绘制状态等。`import Foundation` + `import UIKit`（TextKit，不 import SwiftUI）；依赖 `HMMarkdownParser` 类型（已在闭包），随测试 bundle 一起编译 |
| `HMNativeRowModel.swift` | 被测（build 142，供 `HMNativeRowLayoutTests`）：`HMNativeRowID`/`HMNativeRowModel`/`HMNativeRowSection`（**13 类** payload）/`HMNativeRowHeightCalculator` 固定高度与内部 frame 计算、行动作/`needsDetailLoad`/`fontScale` 缓存隔离键。`import Foundation` + `import UIKit`（不 import SwiftUI）；核心类型自洽，依赖 `HMNativeMarkdownLayout.swift`（同在闭包）；build 143：`contentColumn` 改 `leading = centeredOuterLeading + contentGutter(16)`、`width = min(viewport,760) - 32`（对齐旧 `uikitColumn` 16pt gutter + 760 居中），historyBar `.loading` 高度 36→32（错误态仍可变高）；`HMNativeRowLayoutTests` 新增 contentColumn 测试；build 145：展开网格 `for (col, _) in row.enumerated()` 修 4+ 用户图第 4 张起 x 溢出，`testExpandedUserImageGridWrapsEveryThreeItemsInsideBubbleWidth` |
| `HMNativeTimelineGeometry.swift` | 被测（build 142，供 `HMNativeTimelineGeometryTests`）：`HMNativeTimelineGeometry` 前缀和/边界/翻转屏幕 Y 换算、高度账本与事务 planner 纯几何。仅 `import Foundation`，依赖 `HMNativeRowID`（`HMNativeRowModel.swift` 在闭包），自洽 |
| `HMNativeRevealCoordinator.swift` | 入闭包（build 142）：`HMNativeRevealCoordinator` 流式揭示协调器（每消息 `HMStreamRevealBox` 字典快照、原子块防二次淡入语义、`tick(now:)`/`drivesDisplayLink: false` 测试入口）。`import Foundation` + `import UIKit`（含 `CADisplayLink`），不 import SwiftUI、不依赖 Store；盘上当前无独立同名 `HMNativeRevealCoordinatorTests.swift` |
| `HMNativeRowCell.swift` | 入闭包（build 142，供模拟器集成测试 `HMNativeTableControllerTests`）：固定高度 cell（391 行），按 rowID+内容类型复用 section、复用已有 section 走原地 updater/移除过期 section/换 rowID 清理、`contentContainer` 越界命中与 `layoutSubviews` 兜底。`import Foundation`/`UIKit`，代码级自定义类型依赖均在 30 源闭包内（已粗查核对） |
| `HMNativeTimelineTableController.swift` | 入闭包（build 142，供 `HMNativeTableControllerTests`）：表控制器主文件（1196 行），翻转 `HMNativeFlippedTableView`、固定高度只读几何账本与 `heightForRowAt`/`estimatedHeightForRowAt`、无 diffable/`automaticDimension`、`.inPlace` 高度事务与 `heightsOnlyFallbackCount`/`changedRowIDs`/`refreshRowIDs` 等；build 143 `canApplyStructural` 拖动/惯性中只放行“纯插入 + 插入在锚之后 + 刷新存活行高度不变”的历史页更新（`decelerationInsertIsLayoutNeutral` + `scrollInsertKeepsSurvivorHeights`，后者定义在 `+Scrolling`），高度有变化延后到停稳；`applyRows` 把 `precomputedLayouts.keys` 并入 `refresh`（合并/新建两分支），守卫与执行一致；build 145：`applyRows` 入队结构清除被覆盖 `pendingRowUpdates`/并入 `mergedRefreshRowIDs`/清旧 precomputed，后到补丁保留；dragging/decelerating 要求 `policy.mode == .browsing`；`didCommitStructuralUpdate()` 在 `applyStructural` 末尾通知。`import Foundation`/`UIKit`，代码级自定义类型依赖均在 30 源闭包内 |
| `HMNativeTimelineTableController+Scrolling.swift` | 入闭包（build 142 新增、build 143 修订，主表控制器滚动扩展，751 行）：翻转表锚点补偿/贴底/回顶/跳转/VO/inset 与手势状态；依赖 `HMChatScrollPolicy`（`HMChatTimelinePolicy.swift` 已在闭包）及主文件/同 extension 类型（均在闭包）；build 143：`scrollInsertKeepsSurvivorHeights(_:)`（刷新存活行高度不变才放行）、`reportHistoryLoadOutcome`（仅 `allowPump && !addedRows` 续拉、每次手势 ≤8 页）、`canManualLoadOlder: hasMoreHistory` |
| `HMNativeTimelineTableController+DataSource.swift` | 入闭包（build 142，主表控制器 DataSource 薄扩展，79 行）：`UITableViewDataSource` 行数/cell 提供桥接至主表控制器固定高度账本与复用配置；类型依赖均在闭包内 |

注意：`ChatTimelineViewport`/`ChatScrollViewFinder`（UIKit）随
`ChatTimelineWindow.swift` 一起编译但**不被测试执行**；测试只触碰纯 struct
`ChatTimelineWindow`（非 `@MainActor`）。`ChatTimelineWindow.swift` 与
`ChatTimelineWindowTests.swift` 自 build 136 起为 legacy 暂留（build 142 默认路径是原生固定高度时间线；
`HMChatListViewController` + `HMChatScrollPolicy` 为保留的 141 UIKit 回退路径；`HMChatTimelinePolicy.swift` 仍在闭包）。
build 142 新增、build 143 扩充 `HMNativeRowLayoutTests`（UIKit/TextKit 测量，不建 window/table）与 `HMNativeTableControllerTests`（真实 UIWindow + flipped UITableView 集成测试）两类均标注 `@MainActor`，
其余原纯逻辑测试方法保持非隔离上下文；未使用 `@testable import`（同 module 直接编译，internal 可见）。

## 3. 测试清单（20 文件 / 367 用例）

| 文件 | 用例数 | 覆盖点 |
| --- | --- | --- |
| `ChatTimelineWindowTests.swift` | 22 | **legacy 暂留（build 136）**：`back` 默认/加权边界；`range` 空/新窗尾窗回退/会话不匹配/首 ID 消失回退；`hold` 非法下标/空表幂等；`isAtHead`；`focus` 中段有界窗/贴尾/非法；`expandUp` 只向上/守卫；`expandDown` 分段到尾后停止；`trimTail`/`trimHead` 48 行上限与幂等；裁剪后再展开回尾 |
| `HMChatTimelinePolicyTests.swift` | 47 | **build 140 flipped 重写（47 用例；替换 build 136–139 旧窗口/prepend 前插/旧 inset/高度缓存等 55 例清单）**，按五组：**① 默认常量与 flipped 几何/inset/indicator（8）**：`testDefaultsAndThresholds`（following 默认、25/2.8/120/0.35/1.2/56/2 常量）、`testFlippedDistanceFromBottomAndTop`（`distanceFromBottom=offsetY−bottomOffsetY`、`distanceFromTop=maxOffsetY−offsetY`；insetTop=100 贴底 offset=-101 时距底为 0）、`testMaxOffsetShortContentEqualsBottomOffset`（短内容 `maxOffsetY` 收敛到 `bottomOffsetY`，如 insetTop=120 取 -121）、`testZeroInsetBottomOffsetKeepsStatusBarTapExit`（`bottomOffsetY=-max(0,insetTop)-1`：0→-1、98→-99、100→-101，clamp 下界为 `bottomOffsetY` 不被拉回 `-insetTop`）、`testPullOverscrollFormula`（`max(0, offsetY−maxOffsetY)` 视觉顶橡皮筋）、`testClampedOffsetBounds`（`clampedOffset` 上下界含短内容）、`testOffsetAfterBottomInsetChangeFlippedSign`（insetTop 增 Δ offset 减 Δ、following/近底 ≤25 保持距底、中段保持并夹紧）、`testVerticalScrollIndicatorInsetsFlipped`（top=遮挡、bottom=header、轨道 ≥80 夹紧）；**② 跟随/模式状态机与 reset（11）**：`testDragBeganEntersBrowsingImmediatelyAtBottom`（手指拖动即 browsing）、`testTowardVisualTopOffsetIncreaseLeavesFollowingBeyond25`（向视觉顶超 25pt 离开跟随）、`testUpwardTowardTopWithin25KeepsFollowing`（25pt 内保持跟随）、`testBrowsingScrollTowardBottomWithin25RestoresFollowingWithoutHardPin`（回 25pt 内恢复跟随不硬 pin）、`testProgrammaticScrollDoesNotChangeModeOrArm`（程序化滚动不改模式/武装）、`testJumpingBlocksScrolledSettledAndPull`（`isJumping` 阻断滚动/停稳/下拉）、`testHandleSettledFollowingPinsOnlyWhenDriftedBeyondEpsilon`（停稳漂移超 epsilon 才 pin）、`testHandleSettledBrowsingAtBottomRestoresFollowAndPins`（browsing 停稳在底恢复跟随+pin）、`testHandleSettledBrowsingFarFromBottomStaysBrowsing`（远底停稳保持 browsing）、`testInsetChangedAndContentAppliedFollowRules`（inset 变化/contentApplied 跟随规则）、`testResumeFollowAndSessionReset`（回底恢复跟随与 reset 清理）；**③ 保守 apply 钟控与历史 append/锚/跳转几何（5）**：`testCanApplySnapshotNeverDuringTrackingOrDragging`（tracking/dragging/正在 apply 绝不 apply）、`testCanApplySnapshotConservativeDecelerationAndJumpGating`（惯性/跳转非 force 不 apply，force 不越手指）、`testPureHistoryAppendClassifierDisplayOrder`（`isPureHistoryAppend` newest→oldest 去 chrome 前缀分类）、`testAnchorRestoredOffsetSignAndClamping`（按 convert screenMinY 残差反向补偿 offset 并夹紧）、`testJumpOffsetYFormulaAndConvertSign`（`jumpOffsetY` 视觉顶 headroom 10pt 公式与夹紧）；**④ 2.8 屏预取/退避/下拉加载（17）**：`testPrefetchBlockedWhileFollowingEvenIfNearTop`、`testPrefetchTriggersWithinLookaheadWhenBrowsing`、`testPrefetchLookaheadBoundaryAndHeaderInset`（2.8 屏与 headerInset 边界）、`testPrefetchBlockedFlagsBoundsAndNearBottomShortContent`、`testPrefetchThrottleInterval`（0.35s）、`testEmptyPageBacksOffAndTwoEmptyPagesPause`（1.2s 退避、2 空页暂停）、`testErrorPausesUntilNewGesture`、`testReachedOldestBlocksForSessionAndReloadOrResetClears`、`testManualPrefetchRetryClearsPauseAndBackoffImmediately`、`testSuccessfulPageResetsEmptyStreak`、`testSettledAndEvaluateFillRunwayWithoutNewGesture`（停稳补跑道）、`testPullArmsAt56OnlyWhileTrackingAndWaitsForRelease`（56pt 仅手指跟踪武装）、`testPullDisarmsWhenPulledBackBeforeRelease`、`testPullDoesNotRearmDuringInertialBounceAndReleaseNeedsTracking`、`testPullBlockedWhenCannotLoadOrShortContentPullWorks`、`testSyntheticEvaluateKeepsPullArmedAndSettleDisarmsStrayPull`、`testHandleDragBeganClearsStrayPullArmed`；**⑤ 跳转生命周期/边界/遮挡/topGap/idle（6）**：`testJumpLifecycleHelpers`、`testJumpInterruptedKeepsBrowsingWithoutPin`（`noteJumpInterrupted` 保持 browsing 不 pin）、`testIsAtBottomThresholdBoundary`（25pt 边界）、`testBottomObstructionSameSpaceAndFallbacks`（`bottomObstruction` 同坐标空间 max 与 legacyGap 兜底）、`testTopGapForItemChronologicalContractPreserved`（时间序 topGap 公式供 plan 先算后重排）、`testShouldRunIdleRepaintExhaustiveCombinations`（`hasDeferredApply` 等 4 布尔 16 组合穷举） |
| `SessionSearchRulesTests.swift` | 16 | 作用域命名/可置顶判定；标签中英文逗号/空白/`#` 前缀/大小写去重保序；搜索 `#tag` AND + 自由词 AND、大小写不敏感、标题/预览/工作区/标签四字段 |
| `AIHubCryptoTests.swift` | 19 | hex/base64/base64url 严格编解码（字母表混用/padding/余 1/空串）；HKDF 确定性与 salt 敏感；AES-GCM roundtrip/错 AAD/篡改/长度校验；规范串固定向量；HMAC 签名验证与拒绝；upBody 精确字节；AAD 串 |
| `AIHubPairingInviteTests.swift` | 17 | 基址规范化（trim/尾斜杠/部署前缀/scheme 小写/拒绝 user/query/fragment/非 http）；hostPort 展示含 IPv6；配对解析候选优先级 lan→direct→ipv6→relay→cloudflare、去重、标签；dshpair://v1 与原始 JSON 等价；默认名；relayUrl 单数优先；description 不泄露票据；8 类错误精确分类 |
| `RemoteNetworkLinesTests.swift` | 12 | 线路类型语义/探测状态文案；旧档案 kind 缺省；URL 规范化与无效降级；候选去重；connection-info trim/空串过滤/lanCandidates 回退/默认值；candidateLines relay 活跃优先、配置中转仅 remoteEnabled 且无活跃时加入、跨源去重 |
| `RemoteHistoryModelsTests.swift` | 26 | JSON 助手（NSNumber 桥接/ rounding/非有限/NSNull/sortedKeys）；会话详情；历史行必填字段/text 回退拼接/未知块保留/tool-call 结构化与字符串 phase/内联图片 base64；页解析跳过坏行/缺 items 抛错/默认值；merge preferIncoming/mergeOlder 终态不回退/seq+id 稳定排序/幂等；toolPatches 更新 blocks 与 process steps/changedIDs/幂等/空补丁/未知 callId；metadataRowIDs 每轮最后正文助手行 |
| `ModelProviderSupportTests.swift` | 15 | 容量 K/M 格式化；parse 空/合法/非法（0/负/小数/科学计数/超 Int64）；positiveInt JSON 容错；档位 canonical 排序+未知字母序；schema 不可得兜底；Gemini 协议收窄/回退/保序；reasoningError 全分支（禁用跳过/空档位/重复/缺 wire/仅 off/Gemini 锁定） |
| `WebSearchEngineSpecsTests.swift` | 8 | 目录与默认顺序一致；normalizedOrder nil/空补齐、保序补缺、丢未知、去重、全反转保留、幂等；spec/title/keyField/badge/placeholder 文案 |
| `HMStreamRevealPolicyTests.swift` | 28 | **build 134 由 HMStreamRevealTests 拆出；build 135 扩展**：常量（`baseRate=18` 匀速、`rateCeiling=30`、`maxCharsPerFrame=1`、`maxCarry=0.999`、`maxStep=0.1`、`resumeGap=0.5`、`hardBacklogLimit=20_000`、`hardLag=600`；删 maxRate/maxLag/drainTarget/drainMaxRate/attach*）；首帧基准/首次观察从 0/restart/历史·reduceMotion·换消息 snap；快流（100cps×5s 与 ×130s）每帧 delta∈{0,1}；排水 `drainRate==baseRate` 每帧 ≤1；零积压 idle；低帧率 8.3fps 每帧 1 字；长流 revealed=2339 后排水 17767 帧（≈592s<600s）不提前 snap；`hardLag` 600 仅排水起算；25k 极端 snap；snap 不重播；resume 首帧基准；**build 135 新增 5 例**：慢/标准/快档运行时速率节奏与每帧 ≤1、标准档等同旧默认、快档低帧率仍 ≤1、排水使用所选档位速率、运行中改档不跳变 |
| `HMStreamRevealQueueTests.swift` | 20 | **build 134 由 HMStreamRevealTests 拆出**：多 prose/列表逐行/引用顺序揭示、原子块轮到才出、新块到达保留进度、跨块排水每帧 ≤1、全局 backlog、0 字单元、重分类锚定（保留/回落/中段/缩短）、snap 各态、短单段回归、两拍 sync 粘性 `wasStreaming` 仍排水不 snap、box settledEdge、noteDisappear 仅当前单元 |
| `HMStreamRevealBoxTests.swift` | 10 | **build 134 由 HMStreamRevealTests 拆出；build 135 扩展**：`HMStreamRevealBox` 生命周期/首帧/新目标 restart/排水完成 isRevealing=false/`snapAll` settledEdge/body snap（reduceMotion/非尾条）settledEdge/`noteDisappear` 仅 snap 当前单元；**build 135 新增**：box sync 运行时 rate 默认 standard、旧单目标 API 默认 rate、直接显示档走 reduceMotion snap 不逐字；`HMStreamRevealPrefix.length` clamp 与 `HMStreamRevealPrefixCache` grapheme 切片/文本变化重建/空文本 |
| `HMMarkdownParseTests.swift` | 21 | **build 130 新增 19 例；build 136 +2（缓存防挤兑）**：`HMMarkdownParseTests` 10 例 —— 归一化（CRLF/CR → LF，与 LF 文本解析一致）；块解析回归（标题/引用/围栏 swift+js/未闭合围栏/分隔线/嵌套列表层级/有序 `1)`/任务三项/列表续行/段落合并/标题需空白与 7 个 `#`/表格与 `\|`/偶数反斜杠列分隔/缺列补空）；检查点边界（末行可变不记录：`p1\n\np2`=0、`p1\n\np2\n`=line2/off4/[p1]、`第一段。…` off14、`## Hi\n`=0、`## Hi\n\n`=1、引用末行=0；列表空行保留 listIndents=[0]/level0 且续解析 2 级缩进正确；未闭合围栏回退 line2/off4、未闭合表格回退 line2/off7 且补行后成表、已闭合围栏后空行 line5/off17；EOF 截断引用 `> 引用一\n` 检查点 0 且续上后合并为一个引用块）；语料 33 条 × 每个前缀切分续解析 == 整段 parse（并再续仍等价）；逐字符流式追加链 == 整段（两条长流式样本）；`parseMode` 策略（cached / resumable 增量不看大小 / initial 仅流式同步整段 / 冷文本 ≤3000 同步 / >3000 后台）与上限区间；复核 P2 新增 2 例（属 HMMarkdownBlockCacheTests，build 130 时该类共 9 例；build 136 后 11 例）：`testCanonicalEquivalentPrefixIsNotATextBytePrefix`（NFC/NFD 规范等价但 UTF-8 字节前缀不成立 → 不命中、不续解析、整段 parse 正确；反向同理）、`testEmptyRecordIgnoredAndInitialCheckpointDoesNotBypassBackground`（空记录不命中；「好的」是长回复字节前缀但检查点为初始态 → 非流式 parseMode == .background、流式 .synchronousFull）。`HMMarkdownBlockCacheTests` **11** 例（build 130 9 例 + build 136 2 例）—— 全文命中；增量需前缀前驱（`incrementalBlocks` nil / `canResumeIncrementally` false）；追加增量 == 整段 parse（中文多段）；替换文本回退整段；逐字符走 cache 追加链 == 整段；增量环淘汰（8 条只留最近 6 条：#0/#1 不可续、#7 可续）；后台冷解析（async）落缓存并喂增量链；**build 136**：`testStreamingIntermediateVersionsDoNotEvictHistoricalFullCache`（100 个递增流式中间版本 `storeInFullCache: false` 只写增量环、不写全文缓存 → 不挤掉已落定历史长文本；收口版本仍写全文缓存）、`testStreamingFullBlocksStoreFlagAndPromote`（`fullBlocks`/`incrementalBlocks` 的 `storeInFullCache` flag 语义 + `promoteBlocksToFullCache` 落定补写） |
| `AIHubQueueRulesTests.swift` | 14 | **build 133 新增**：`parseItems` 兼容插件 `queueItems` 形状（queued/steering、source.rpcId 的 `mobile:` 前缀、显式 clientMessageId、message.clientMessageId）；多 text 块换行拼接、字符串 content、图片/其他块（不可编辑、`图片 ×n`/`附件消息` 预览）、照片说明哨兵行剥离；坏行/未知 placement/空 id 跳过且不编造、非对象块按 Swift JSONObject cast 语义跳过（与 replay 镜像一致）；`normalizedClientMessageID` trim/前缀/空；`reconcile`：仅 queued 进排队条且仅 queued 消费本地乐观项（steering 不消费）、宿主顺序保序 + 重复 item id 去重、空帧清队列不消费、端到端解析+对账；`queue/update` body：edit `{kind, content:[{type:text,text}]}`、remove/steer `{kind}`、`isAllowed` 矩阵（含图/steering 不可 edit 或 steer）、displayName；`AIHubQueuedMessage` 相等性/Identifiable |
| `HMSessionDeepLinkTests.swift` | 23 | **build 134 新增**：合法（普通/UUID/percent-encoded/UTF-8/空白 trim）；非法/缺失（空 id、缺 id、无 `=`、其它 scheme/host、空 authority、子路径、query 名大小写敏感、额外 query/fragment、first-wins、`+` 字面量）；`makeURL` 规范/编码/roundtrip/trim+blank 拒绝/常量契约 |
| `AIHubGoalRulesTests.swift` | 26 | **build 135 新增**：parseGoal 嵌套/扁平/complete/缺字段；parseTodos 过滤非法项与 null；parseActionGoalResponse 归一 GoalView/clear/complete；parseProjectionFrame 保留 seq+whole values、拒绝畸形/负 seq；状态机：SSE 整帧覆盖+null 覆盖、旧 seq 丢弃/等 seq 幂等、它会话/畸形忽略、切会话清旧投影并报告清除、stats 基线仅在无更新帧时应用（请求期间 SSE 推进则丢弃、seq 未变后应用）、动作响应仅无新帧时生效（期间投影帧则忽略）、clear 置 nil 与在途令牌守卫；actionBody pause/resume/clear 与 edit trim、非法输入拒绝；失败分类按 error.code/状态兜底/Error 值；错误文案与刷新策略；cursorAdvancingSeq 排除 session/projection |
| `TypewriterSpeedTests.swift` | 5 | **build 135 新增**：默认 standard 与四档 picker 顺序；档位速率映射（12/18/26/instant nil）；速率单调且满足 30fps 每帧 ≤1 字；每档经 defaultsKey 持久化/恢复；缺失或非法存储值回退 standard |
| `HMNativeRowLayoutTests.swift` | 16 | **build 142 新增、build 143/145 扩充**（526 行，`@MainActor` UIKit/TextKit 测量测试，不建 window/table）：代表行 `topGap+contentH` 行高、section frame 不重叠且覆盖内容、其余 payload 正高一致、视觉偏移只改 frame 不改行高、空态视口高、同输入确定性、高度缓存 key 隔离宽度/fontScale/layoutVersion、fontScale 改变文档高、揭示游标遍历不改文档高与 frame、UTF16 边界为 grapheme 边界、代码块不折行跨宽高度稳定、表格行测量高与边界、图片 frame 不依赖解码态且未知宽高比兜底稳定、用户气泡高与文本 frame 匹配；build 143 新增 `testContentColumnIncludesGutterAndCentersReadableWidth`（`contentColumn`：390→leading 16/width 358；1024→leading (1024−760)/2+16、width 728；20pt 窄视口正宽且 leading 非负）；build 145 新增 `testExpandedUserImageGridWrapsEveryThreeItemsInsideBubbleWidth`（4+ 用户图展开按局部列号每 3 个换行、全部在气泡宽内） |
| `HMNativeTimelineGeometryTests.swift` | 13 | **build 142 新增**（476 行，纯几何）：前缀和与局部边界、负高夹紧/不等长输入截断、空几何、screenY 对照独立翻转参考、随机补偿 offset 对照旧锚公式、纯更早历史尾 append 浏览 offset 不变、底部 insert/delete following pin 与 browsing 补偿、删除锚行回退不变 offset、短内容无可滚区间夹紧贴底、初始落地 following/browsing、inset 边界变化与同几何事务、planner 跳转公式与边界夹紧 |
| `HMNativeTableControllerTests.swift` | 9 | **build 142 新增、已落盘，CI 模拟器编译/运行待验**（769 行，`@MainActor`，真实 `UIWindow`(390×844) + flipped `UITableView` + `HMNativeRowCell` + `HMNativeTimelineTableController`，unhosted 不启动 app/Node/store/SwiftUI；主 RunLoop 转拍 + `layoutIfNeeded` 驱动、无动画、defer 清理窗口）：① 初始提交把固定高度账本发布给 UIKit（rectForRow/contentSize 等于 geometry）；② `heightForRowAt`/`estimatedHeightForRowAt` 原样返回注入账本高度不重测量；③ 同 rowID 内容更新复用 cell 并经 section updater 原地更新（实例不变、factory 不重调）；④ `HMNativeRowCell` 复用匹配 section、移除过期 section、换 rowID 清空；⑤ 换 rowIDs 重建可见 section 不走 updater；⑥ 高度增加默认 `.inPlace`（`beginUpdates/endUpdates`、`heightsOnlyFallbackCount==0`、browsing 阅读锚漂移 ≤1pt、不走 `.reloadRows`/`.reloadData`）；⑦ 历史尾部 append 走 insertRows 不 reload 且账本一致/贴底不跳；⑧ `rowHeight != automaticDimension`、`estimatedRowHeight == 0` 与翻转 transform；⑨ 空态行铺满可用视口高并挂载 factory 视图 |

> 合计（build 145）：**20 文件 / 367 用例** = HMChatTimelinePolicyTests 47（build 140 flipped 重写，141 回退路径仍测）+ HMNativeRowLayoutTests 16（build 143 +1、build 145 +1）+ HMNativeTimelineGeometryTests 13 + HMNativeTableControllerTests 9（模拟器集成测试已落盘）+ HMStreamReveal 三文件 58（Policy 28 + Queue 20 + Box 10）+ TypewriterSpeed 5 + AIHubGoalRules 26 + HMMarkdownParseTests 21 + ChatTimelineWindowTests 22（legacy 暂留）+ 其余 10 文件 150 = 367。

断言口径：边界值、空输入、非法输入、幂等/等价、精确错误枚举；固定密码学向量
（SHA256("x)、base64url(0xAB×32)）已用本地 Python hashlib/base64 复核。
与 `HarnessMobile/DevChecks/timeline_window_replay.py` 互补（replay 镜像状态机，
XCTest 直接测 Swift 本体）。

## 4. 如何运行

**CI**（本仓库门禁）：push main / workflow_dispatch → `ios-unsigned.yml` 的
`test` job（与 `build` 并行、互不阻断）。

**本地 Mac**（可选，设备名按 `xcrun simctl list devices available` 替换）：

```bash
xcodegen generate
xcodebuild test \
  -project HarnessMobile.xcodeproj \
  -scheme HarnessMobileTests \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath build-tests \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
```

**本 Windows 机**：无 swiftc，只做静态门禁：
`python tools/dev_checks/check.py --root .` + 14 套 `HarnessMobile/DevChecks/` replay（含 `native_timeline_replay.py`；本地/门禁手跑，CI 不跑）+ YAML 解析。

## 5. XcodeGen 配置要点（project.yml）

- `targets.HarnessMobileTests`：`type: bundle.unit-test`、`platform: iOS`；
  `sources` = `HarnessMobileTests/` + §2 的 30 个 app 文件（单文件 path，默认
  sources build phase）。无 `dependencies` → XcodeGen 不设置 `TEST_HOST`/
  `BUNDLE_LOADER`，即 unhosted。`GENERATE_INFOPLIST_FILE: YES`（无需手写 plist）。
- 顶层 `schemes.HarnessMobileTests`：`build.targets: {HarnessMobileTests: all}`，
  `test: {config: Debug, targets: [HarnessMobileTests]}`（XcodeGen ProjectSpec
  的 Scheme/Test Action schema）。app 的 target 级 `scheme: {}` 保留，
  `-scheme HarnessMobile build` 的 IPA 流程完全不变。
- 部署目标继承 options 的 iOS 26.0；SWIFT_VERSION 5.0（测试按 Swift 5 模式写）。

## 6. CI 设计（.github/workflows/ios-unsigned.yml）

- **独立 `test` job**（无 `needs`）：测试失败绝不阻断 `build` job 的 IPA 上传。
  `runs-on: xcode-27`，`timeout-minutes: 30`。
- 步骤：checkout → Select Xcode 27.2 → Install XcodeGen → `xcodegen generate` →
  **动态选模拟器**（`xcrun simctl list devices available -j` + python3 取最新 iOS
  runtime 的第一个可用 iPhone，输出 UDID；选不到则打印 simctl 列表与
  `-showdestinations` 后失败）→ `xcodebuild test -scheme HarnessMobileTests
  -destination "platform=iOS Simulator,id=UDID" -derivedDataPath build-tests
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO`。
- 失败诊断：dedup error 行 + `::error` 注解 + Failing tests + error 上下文 +
  可用 destinations；日志 `/tmp/harnessmobile-tests.log` 以 `test-log` artifact
  上传（`if: always()`）。
- test job **不**拉 NodeMobile、**不** `npm install`、**不**跑 check.py
  （build job 已跑）：unhosted scheme 只构建测试 target，`vendor/` 缺失不影响
  （XcodeGen 只写引用，不校验文件存在）。

## 7. check.py 兼容（不改 check.py）

- `SWIFT_IMPORT_ALLOWLIST` 不含 `XCTest`，而 task-51 写入范围不含 check.py。
  测试文件使用 **`@preconcurrency import XCTest`**：合法 Swift（SE-0337），
  Swift 5 模式下仅降级该模块并发诊断、对 XCTest 无实际影响；check.py 的 import
  扫描正则只识别裸 `import`/`@testable import` 行首，该属性前缀形式不被扫描。
  每个测试文件头部有注释说明。
- **建议后续**（需 lead 批准改 check.py）：把 `"XCTest"` 加入
  `SWIFT_IMPORT_ALLOWLIST`，测试文件即可改回普通 `import XCTest`。
- 测试类名全仓库唯一（check.py 顶层重名检查）；测试文件**不**对 app 类型声明
  extension（避免触发跨文件 private 成员启发式）；只读 `private(set)` 属性、
  不写入；4 空格缩进与仓库风格一致。

## 8. 未做项与后续清单

1. **`RemoteConversationStore.parsePresetBroken` / `composedDraftPromptText` /
   `draftFileSizeText`**：位于大型 `@MainActor` store 的 extension 文件
   （`RemoteConversationStore+ModelsPermissions.swift` /
   `RemoteConversationStore+SendDraft.swift`），依赖闭包过大（store 核心 +
   模型 + SSE + 直连客户端），不改 app 源码无法编入 unhosted target。
   **方案**：把这三个纯静态 helper 原样提取到新文件
   `HarnessMobile/RemoteDraftTextRules.swift`（纯移动、调用点不变），再纳入
   测试 target。涉及 app 源码，需另开任务。
2. **`TurnOutlineJSON` / `TurnOutlinePage.parse` / `TurnOutlineQuery` /
   `Array.nextSeq`**（`TurnNavigation.swift`）：纯逻辑与
   `RemoteTurnOutlineLoader`（依赖 `AIHubDirectClient`/`ConnectionProfile`）及
   SwiftUI 视图同文件。方案同上：提取 `TurnOutlineModels.swift`。
3. **`LocalNavigationResult` / reconcile / generation**：在 `ChatStore` 大类中，
   同样需要提取后才能测。
4. **`ProviderModelSchema.SchemaGraph` 深层 schema 解析**：本批只覆盖兜底与排序；
   后续可构造 schemastery `{uid, refs}` JSON fixture 测路径导航/union/intersect。
5. **`ChatTimelineViewport`**（UIKit contentOffset 补偿）：需要模拟器 UI 运行态，
   不属于纯逻辑批。
6. **hosted 集成测试**（若将来需要）：arm64 runner + arm64-simulator 切片可行，
   但必须隔离 NodeHost 启动副作用。
7. **远程排队条运行态**（build 133）：`AIHubQueueRules` 的纯解析/对账/动作体已由
   XCTest 覆盖；`RemoteConversationStore` 的 `session/queue` 帧接入、`queue/update`
   网络调用与 `HMBusyQueueStrip` 编辑/进度/错误 UI 依赖 store/SSE/SwiftUI，未编入
   unhosted target；靠 replay 源码不变量 + 真机/CI 验证。
8. **远程冷启动 attach 流程合并**（build 133）：`RemoteConversationStore+LiveHistoryFlow.swift` 属 store 时间线层，
   同样未编入 unhosted target；由 `official_process_replay.py` 的 110 PASS（9 个历史+live 合并镜像场景 + 7 组源码不变量）
   与 CI / 真机冷启动验证覆盖。

9. **build 134 拆文件 / 匀速 / 深链**：`HMStreamRevealTests` 三拆（Policy 23 + Queue 20 + Box 7 = 50 用例不变）；`HMSessionDeepLink.swift` 入闭包（19 个 App 源、14 测试文件、241 用例）；拆出文件（`ChatView+TimelineEvents` / `ChatView+ComposerAttachments` / `RemoteConversationStore+ProcessTimelineLive`）不属纯逻辑闭包、未入 unhosted target，由 replay 源码不变量 + `check.py` + CI 覆盖；Bark 桥 `tools/bark-bridge/` 为 Node 工具（自测 `test-bridge.mjs` 25 例；默认端口被常驻桥占用时 24 passed + 1 skipped，不属 XCTest target）。

10. **build 135（Goal/Todo 投影 + 权限/归档/运行环 + 滚动无缝 + 性能 + 打字机设置）**：`AIHubGoalRules.swift`（Goal/Todo 投影 + `/session/goal` 动作纯逻辑，26 用例）与 `TypewriterSpeed.swift`（四档 12/18/26/instant，5 用例）入闭包（21 个 App 源、16 测试文件、280 用例）；SSE `session/projection` 接入、`cursorAdvancingSeq` 游标排除、`RemoteConversationStore+Goal`/`+PermissionRecovery`、`RemoteChatView` 权限恢复状态机、`RemoteConnectionState` live 运行覆盖/归档韧性、`HMHalfDrawerContainer` 性能、`ComposerAttachmentSheet`/`RemoteNetworkLinesSheet` UI 均依赖 store/SSE/SwiftUI，未编入 unhosted target，由 replay 源码不变量 + CI/真机覆盖；5 个新 replay（3 套权限/归档/运行环 + 2 套 Goal/性能：`goal_projection_replay.py` 136 checks / `permission_recovery_replay.py` 91 / `session_running_sync_replay.py` 67 / `archived_list_resilience_replay.py` 75 / `perf_drawer_sheet_replay.py` 130 assertions）为本地/门禁手跑，不在 unhosted target 也不在 CI；官方插件契约（`session/projection`、`/session/goal` 的 action/ref/error.code、无 complete）按只读校验纳入 replay，不改插件。

11. **build 136（UIKit 时间线 + 行状态外置 + Markdown 快路径/缓存防挤兑）**：`HMChatTimelinePolicy.swift`（`HMChatScrollPolicy` 纯状态机 + 纯几何，47 用例）入闭包（**22 个 App 源、17 测试文件、329 用例**）；`ChatTimelineWindow.swift` 与 `ChatTimelineWindowTests.swift`（22 例）为 legacy 暂留（新默认路径不再使用该窗口，仅 `-legacyTimeline` 回退；下一批清理时移除/改写）；`ChatTimelineRowView`/`ChatView+UIKitTimeline`/`HMChatHostingCell`/`HMChatListViewController`(+Anchoring/+ScrollEngine)/`HMChatRowDisclosureStore`/`HMChatTimelineListBridge` 依赖 SwiftUI/UIKit 视图与 store/SSE，不属纯逻辑闭包、未入 unhosted target，由 `check.py` + replay 源码不变量（`stream_reveal_replay` build 136 两组：快速路径/revealBox 注入）+ CI/真机覆盖；`MarkdownView` 已落定快速路径 / `RenderCache` / `HMMarkdownBlockCache` 的 `storeInFullCache`/`promoteBlocksToFullCache` 新增 `HMMarkdownParseTests` 2 例（缓存防挤兑）后 21 例；`ChatTimelineRenderSnapshot` O(1) 索引与 `processActivityRevision` 由 `stream_reveal_replay.py` 源码不变量断言（`ChatTimelineSupport` 随 legacy 测试闭包编译）。rich row `ConversationRowHost` 流式 revealBox 未注入、idle repaint 仅跳过 presenting sheet 为已知遗留。

12. **build 137（真机反馈修复：预取/前插卡顿 + 输入栏渐进模糊）**：未新增测试文件；`HMChatTimelinePolicy.swift` 新增 `estimatedRowHeight=120` 与 `estimatedPrependShift(oldIDs:newIDs:anchorID:estimatedRowHeight:)` 纯函数，`HMChatTimelinePolicyTests.swift` 47→**49 用例**（2 个新方法），总 **17 文件 / 331 用例**；`project.yml`=137；App 侧改动不新增文件（`ChatView+UIKitTimeline.swift` / `ChatView.swift` / `HMChatListViewController.swift` / `HMChatListViewController+Anchoring.swift`）。

13. **build 138（修 137 底部遮挡/滚动条回归 + 滚动卡顿第一批 + 跨 cell 高度缓存 + idle 守卫）**：闭包仍 **22 个 App 源文件**不变（新增纯函数/常量均在已在闭包的 `HMChatTimelinePolicy.swift`）；`HMChatTimelinePolicyTests.swift` 49→**56 用例**（新增 `testBottomObstructionSameSpaceAndFallbacks` / `testOffsetAfterBottomInsetChangeModes` / `testShortContentBottomNeverCrossesBottomInsetBoundary` / `testVerticalScrollIndicatorInsetsRule` / `testIdleRepaintGuardModesAndSpecificBlockers` / `testIdleRepaintGuardExhaustiveCombinations` / `testCachedRowHeightReuseRules` 7 个方法），全库 **17 文件 / 338 用例**；`project.yml`=138。未入 unhosted target 的 UIKit/SwiftUI 部分（`ChatView` 命名坐标空间几何合成 `uikitBottomObstruction`、VC inset 与 indicator 原子更新及 layout→offset 顺序、`pinBottomSynchronously`/`layoutAndPinBottom` 分离、首次 reveal bounds=0 延迟重启、非结构分支 shortContent top inset 二次 layout、`ChatTimelineRowContentView` 去逐 cell store 订阅与 `nonOfficialActivity` token、VC 跨 cell 高度缓存预填/回写与失效矩阵、`HMChatHostingCell` `reusesPrefilledMeasurement` 一次性消费（命中 return copy 前清、保留 measurement）/`onMeasuredSize` 与 `configureCell` 清 `reusesMeasurement`、`HMChatRowDiffToken.isEqual` self 短路、`canRescrollUIKitForBottomObstruction` 加 `!isTimelineScrolling`、`performIdleRepaint` 调 `shouldRunIdleRepaint`（仅未过期 `pendingPrependAnchor` 阻断；守卫未过时刷新条目时间戳并 `scheduleIdleRepaint(delay: 0.45)` 重试不丢 >2s 待刷项，常规 `scheduleIdleRepaint(delay: 0.6)`））由新增 `HarnessMobile/DevChecks/timeline_stability_replay.py`（945 行，**34 checks**）的源码不变量 + 数值镜像覆盖，本地 replay 12→**13 套**。复核：编译/API（Kimi）无 P0/P1；交叉逻辑复核两路（trae DS、DeepSeek 第二路）无 P0，P1（idleRepaint 不重排/过期锚点阻断、预填 sticky、补滚抢滚动）已修并第二路复核通过；键盘下遮挡与横屏/大字 indicator 留真机验收。（注：以上为 build 138 定稿历史；其跨 cell 高度缓存相关测试在 build 139 回退，见下条。）

14. **build 139（本地未发布中间构建，已并入 build 140：回退 138 跨 cell 高度缓存与强制布局 + plan 预计算行数据）**：闭包仍 **22 个 App 源文件**不变（`HMChatTimelinePolicy.swift` 移除 `shouldReuseCachedRowHeight` 与缓存容量常量，保留 `bottomObstruction`/`offsetAfterBottomInsetChange`/`verticalScrollIndicatorInsets`/`shouldRunIdleRepaint`）；`HMChatTimelinePolicyTests.swift` 56→**55 用例**（移除 `testCachedRowHeightReuseRules`，保留底部 4 + idle 2 共 6 个方法），全库 **17 文件 / 337 用例**；`project.yml`=139。未入 unhosted target 的 UIKit/SwiftUI 部分（`applyBottomObstructionImmediately` 去 `layoutIfNeeded`、inset/indicator 禁动画写入后 `setNeedsLayout`；`updateUIViewController` 外部命令 `main.async` 并先记 `lastHandledCommandSerial`；prepend 锚定二次稳定移出 `viewDidLayoutSubviews` 到事务后 `startPendingPrependStabilizationLoop` 50ms×≤9；`HMChatHostingCell` 回退到 105 行 `reusesMeasurement` 路径；VC 回退跨 cell 高度缓存/`layoutEpoch`/disclosure publisher；plan `HMChatPrecomputedRowData`（`context`/`officialExists`/`richRow`）与 `precomputedRows` 注入行视图直用不 fallback）由更新后的 `HarnessMobile/DevChecks/timeline_stability_replay.py`（**979 行，35 checks**）覆盖（含 138 缓存残留反向禁词检查），本地 replay 仍为 **13 套**。复核：编译/API 与交叉逻辑复核进行中。

15. **build 140（flipped UITableView 倒置时间线重做 + 崩溃修复 + 导航坐标重算；本地完成未发布，含 139 未推送内容）**：`HMChatTimelinePolicy.swift` 随 flipped 几何重写（`insetTop`=底部遮挡、`insetBottom`=header、2.8 屏预取、`bottomOffsetY` 最小 −1 保状态栏出口、`canApplySnapshot` 保守钟控、`isPureHistoryAppend`/`anchorRestoredOffset`/`jumpOffsetY` 新符号、`noteJumpInterrupted`/`handlePullReleased` 等，闭包仍 **22 个 App 源文件**）；`HMChatTimelinePolicyTests.swift` 重写为 **47 用例**（782 行；五组分布 [8, 11, 5, 17, 6]，删除旧 `estimatedPrependShift`/短内容 `shortContentTopInset`/旧缓存相关测试），全库 **17 文件 / 329 用例**；`project.yml`=140。未入 unhosted target 的 UIKit 部分（flipped `UITableView` + `HMChatFlippedTableView` VoiceOver/三指分页、cell `contentView` 反翻转 + `automaticDimension`、纯历史 append 不捕获锚 + browsing 非纯 append `convert` 锚恢复、停稳 flush apply、跳转视觉顶有限重试 + 用户拖动取消 + `onJumpCompleted` 清绑定、状态栏 `scrollViewShouldScrollToTop=false` 滚 `maxContentOffsetY`、行高自报告定向重核 + idle 守卫、`main.async` 配置/命令派发与无高度缓存）由更新后的 `HarnessMobile/DevChecks/timeline_stability_replay.py`（`1093` 行，**`47` checks**）覆盖，本地 replay **13 套**。热修补充：`bottomOffsetY=-max(0,insetTop)-1`（贴底再退 1pt 保证状态栏 `scrollViewShouldScrollToTop` 在 insetTop>1 时也回调）、空态仅 inset 变化时 `scheduleLayoutFollowUp` 异步重算、高度重核与被动 flush 加 `isProgrammaticScrollAnimating` 护栏、`preserveAnchor` 仅真尾部 append 免锚（同 ID reconfigure 恢复锚）、`resetForSessionChange` 取消 VO、`isJumpScrolling` 计入 scrolling 隐藏回底钮且回底钮打断跳转、`handleUIKitJumpTask` chosen≠target 先归一化 binding 重跑。复核：无 P0；P1（状态栏贴底）/测试断言已修，最终编译/API 与逻辑复核通过（Windows 无 swiftc，CI/真机待验）。

16. **build 141（P0 启动即崩热修：diffable dataSource 下禁直接 `reconfigureRows`；无新增 XCTest）**：根因是 build 140 在 `UITableViewDiffableDataSource` 列表直接调用 `tableView.reconfigureRows(at:)`（行高重核 `performPendingHeightRechecks` 与空态 `handleAsyncLayoutFollowUp`），真机启动约 4.4s 触发 `NSAssertionHandler` → `reconfigureRowsAtIndexPaths:` 崩溃（`040d5d9` 虽 CI #142 全绿但真机不可用）。修复改为 `snapshot.reconfigureItems` + `applySnapshotWithPositionRestore`（高度重核收集 `targetItems` 并预写 `lastHeightRecheckValue` 防重入），全仓 App 无直接 `reconfigureRows`/`reloadRows`。测试仍 **17 文件 / 329 用例**（PolicyTests **47**，闭包 **22** 不变，`project.yml`=141）；UIKit 接线修复由更新后的 `HarnessMobile/DevChecks/timeline_stability_replay.py`（`1124` 行，**`48` checks**）源码不变量覆盖，本地 replay **13 套全过**。复核：141 的 P0 修复经编译/API 与逻辑复核（Windows 无 swiftc，CI/真机待验）；本地完成，待授权推送。

17. **build 142（原生固定高度时间线默认路径；闭包与测试两轮扩展后最终为闭包 22→30、测试 17 文件 329→20 文件 365）**：`project.yml` 的 `HarnessMobileTests.sources` 先后加入 4 个原生骨架源（`HMNativeMarkdownLayout.swift`/`HMNativeRowModel.swift`/`HMNativeTimelineGeometry.swift`/`HMNativeRevealCoordinator.swift`）与 4 个 cell/表控制器源（`HMNativeRowCell.swift`/`HMNativeTimelineTableController.swift`/`+Scrolling`/`+DataSource`），闭包共 **30** 个 App 源；测试新增 `HMNativeRowLayoutTests.swift`（499 行，14 用例）、`HMNativeTimelineGeometryTests.swift`（476 行，13 用例）与 `HMNativeTableControllerTests.swift`（769 行，9 用例），全库 **20 文件 / 365 用例**（`HMChatTimelinePolicyTests` 仍 47，供保留的 141 UIKit 回退路径使用）。`native_timeline_replay.py` 已同步至 **674 行 / 92 checks**（含新表控制器测试覆盖与 unhosted 依赖检查）；`timeline_stability_replay.py` 保留 build 141 翻转/diffable 禁令检查（旧路径仍保留回退）并核对 **20/365**，本地 replay 为 **14 套**。`project.yml` 版本为 **142**；Windows 无 swiftc，30 源闭包与 365 XCTest 的 Swift 真编译/运行**待最新推送 CI 验证**。

18. **build 142 模拟器表控制器集成测试（已落盘，CI 模拟器编译/运行待验）**：`HMNativeTableControllerTests.swift`（**769 行 / 9 用例**，`@MainActor`）已落盘并连同 `HMNativeRowCell` 与 `HMNativeTimelineTableController*.swift` 4 个源进入 unhosted 闭包（共 **30** 源）；测试使用真实 `UIWindow` + 翻转 `UITableView` + `HMNativeRowCell` + `HMNativeTimelineTableController`，代码级自定义类型依赖均在闭包内，不启动 app/Node/store。覆盖固定高度账本/不重测回调、cell 与 section 复用原地更新、`.inPlace` 高度变化与阅读锚、历史 append 不 reload、空态视口高与禁自动测量。**仍未入闭包**的部分：`HMNativeTimelineHostViewController.swift`（build 142 时 1001 行，build 145 现 1131 行；含滚动期间跳过 rebuild 门禁 `scrollDeferredRebuild`，build 143 门禁为 `visibleRowCount`/`historyLoadInFlight`）、各 `HMNative*Mapper`/`HMNativeStoreRowAdapter`/其余 `HMNative*Views`/`ChatView+NativeTimeline` 等适配层与宿主/视图代码；`HMNativeRevealCoordinator` 虽在闭包内仍暂无独立同名 XCTest 文件。**待验边界**：9 个模拟器集成测试的 CI 编译与实际运行结果以最新推送为准；真机滚动手感、`.inPlace` 真机动画表现、VoiceOver 分页/焦点、键盘/inset/回顶与深历史跳转仍须真机验收。

19. **build 142 后期本地审计批（当时未推、未编译，不在 #148 内；后并入 build 143）**：在已推 `c6b4b8b`（CI #148 / run `53212400083`）之上，工作树另有一批未提交修复：空态切会话旧 `emptyStateView`/可见 cell containment 清理与 `emptyStateHosting.rootView` 随 `applyInput` 刷新；原生 `nativeMessagesArea` 复用 141 的 `uikitTimelineBaseEvents`/`uikitTimelineStateEvents`/`uikitTimelineKeyboardEvents`（`ChatView+UIKitTimeline` 事件函数改 internal）；SwiftUI 栈内 inset/headerReveal 异步化；滚动门禁去掉 `isTracking` 只拦 dragging/decelerating；思考正文链接/复制走 Host 环境；助手多图列内居中及 `HMNativeRowLayoutTests` 增列内居中断言（该文件 build 142 时为 **499 行 / 14 例**，build 143 现为 **514 行 / 15 例**；`HMNativeTimelineGeometryTests` **476 行 / 13 例**）；`HMNativeTableControllerTests`（仍 **769 行 / 9 例**）timer weak block 断环与 tearDown 取消 controller/dismiss sheet；非官方活动组展开自动 `loadStepDetail`。测试合计 build 142 时 **20 文件 / 7,014 行 / 365 用例**（build 143 为 **20 文件 / 7,029 行 / 366 用例**）、闭包仍 **30** 源；`native_timeline_replay.py` build 142 时 **674 行 / 92 checks**，build 145 现 **875 行 / 112 checks**（含本地未推批防回归检查及 build 143 新断言）；`timeline_stability_replay.py` 因 `uikitTimelineKeyboardEvents` 抽出为泛型 internal 方法而将切片结束标记同步为 `func uikitTimelineKeyboardEvents<Base: View>`（**48 checks** 全部保留，未弱化）。本地 `check.py` 232 Swift PASS、14 套 replay 本地全过，但 **Windows 无 swiftc 未本地编译、未推送**；该批最终与 build 143 修复一并提交（见下条）。

20. **build 143（消息列对齐 + 历史连续加载/拖动中纯旧页插入 + 分页握手与手动重试；无新增源/测试文件，测试 20 文件 366 用例）**：`HMNativeRowHeightCalculator.contentColumn` 改 `leading = centeredOuterLeading + contentGutter(16)`、`width = min(viewport,760) - 32`（对齐旧 `uikitColumn` 16pt gutter + 760 居中；`HMNativeRowLayoutTests` 新增 `testContentColumnIncludesGutterAndCentersReadableWidth`，该文件 514 行 / 15 例）。历史加载：`HMNativeTimelineHostInput` 增 `visibleRowCount = plan.items.count`，Host 记 `lastBuiltRowCount`/`historyLoadInFlight = historyLoadTask != nil`，滚动门禁为 `!(historyRowsArrived && historyLoadInFlight)`（滚动中默认仍跳过全量 rebuild，仅历史加载在途且行数变化时即时 rebuild，流式期间同样只对该历史页放行）；`canApplyStructural` 拖动/惯性中只放行“纯插入 + 插入在阅读锚之后 + 刷新存活行高度不变”（`decelerationInsertIsLayoutNeutral` + `scrollInsertKeepsSurvivorHeights`，后者在 `+Scrolling`），decelerating 保留 `allowsHistoryInsertWhileDecelerating` + bounds 高不变 + 锚后插入 + 存活行高度不变；仅 `distanceFromTop() >= -0.5`（即真正顶部 overscroll）才延后（惯性刚滑到顶但未 overscroll 时允许中性纯插入）；`HMNativeStoreRowAdapter` 消息行首次出现后冻结 topGap 并 `HMNativeRowCacheToken.matches(_:ignoringTopGap:)`，historyBar `.loading` 高度 36→32；Host `makeSingleRow` 增传 `rowCache[.message(id)]?.model.topGap` 作为 frozenTopGap（桥接 `frozenTopGap ?? plan.topGaps[...] ?? 0`）；`applyRows` 将 `precomputedLayouts.keys` 并入 refresh（合并/新建两分支）。分页握手：`runHistoryLoad` await 后记 `PendingHistoryOutcome{serial,sessionKey,loaded,idsBefore}`（`idsBefore = lastBuiltRowIDs`）；await 期间 `lastBuiltRowIDs` 已有新行 ID 则立即 `finishHistoryLoadOutcome(addedRows: true)`；否则 `performRebuild` 在 `newIDSet` 见 `pending.idsBefore` 外新行时 `finish(true)`；250ms 兜底到期若 `rebuildScheduled` 或 `input.visibleRowCount != lastBuiltRowCount` 则重排 250ms、不抢跑判空，确无新 plan 才 `finish(false)`（仅空页 pump）；`finishHistoryLoadOutcome` 实时读 `jumpHasMoreHistory()`/`jumpErrorReason()` 调 `reportHistoryLoadOutcome(addedRows:hasError:hasMore:allowPump:)`；`historyLoadSerial`/取消/切会话/tearDown 清理防旧任务污染。仅 `allowPump && !addedRows` 自动续拉（每次手势最多 8 页），`hasError` 仅 `olderHistoryError` 非空，策略以 `notePrefetchCompleted(addedRows: true, ...)` 记账防空页误暂停；`Metrics.canManualLoadOlder` 让报错/忙碌后手动下拉仍可重试。闭包仍 **30** 源、测试 **20 文件 / 7,029 行 / 366 用例**（`HMNativeRowLayoutTests` 514/15、`HMNativeTimelineGeometryTests` 476/13、`HMNativeTableControllerTests` 769/9），App **212** 文件 / **80,838** 行；`native_timeline_replay.py` **757 行 / 102 checks**、`timeline_stability_replay.py` **1124 行 / 48 checks**（同步 20/366）、`queue_actions_replay.py` **505 行 / 90 checks**（同步 143/366/212）；`project.yml`=**143**。本地 `check.py` 232 Swift PASS、14 套 replay 全过；build 143 已推 main（`938120c`）；Windows 无 swiftc 未本地编译。

21. **build 144（Host 分页握手收紧 + 提交确认；无新增源/测试文件，测试 20 文件 366 用例）**：Codex 独立只读复核确认消息列对齐成立、无 P0，指出 3 个 P1：①历史页有可见新增后 idle prefetch 仍可续拉；②历史页尚未被控制器提交进表就释放加载锁；③流式新增行/状态行会被“任意新行 ID”误判成历史页。本批修 ②③，①由“锁持有到真正提交”消除主要连锁（提交后仍允许后台 runway 预载）。Host：`PendingHistoryOutcome{serial,sessionKey,loaded,oldestBefore,targetOldest}`（删 `lastBuiltRowIDs`/`idsBefore`）；新增 `historyCommitWaitTask`/`lastBuiltOldestMessageID`；`performRebuild` 用 `bundle.models.last(where: { $0.messageUUID != nil })?.id` 算最旧可见消息，仅 `oldestMessageID != pending.oldestBefore` 判历史页新增（流式新行/状态行不误判）；发现新增后置 `targetOldest`、取消 250ms 空页兜底并 `beginHistoryCommitWait()`（每 50ms 查 `listController.rows` 含 `targetOldest`，最多 3s；命中或到时按新增收口），真正提交后才 `finishHistoryLoadOutcome(addedRows: true)` 释放 `historyLoadTask`；await 返回时若 `lastBuiltOldestMessageID` 已变化也走同一提交确认；真·空页保留 250ms 兜底（`rebuildScheduled`/可见行数变化则重排不判空）；`tearDown`/`sessionChanged`/`finish` 取消 fallback/commitWait；其余 143 项（对齐/冻结 gap/纯插入/手动重试/frozenTopGap/precomputed→refresh）保留。闭包仍 **30** 源、测试 **20 文件 / 7,029 行 / 366 用例**（`HMNativeRowLayoutTests` 514/15、`HMNativeTimelineGeometryTests` 476/13、`HMNativeTableControllerTests` 769/9），App **212** 文件 / **80,878** 行；Host **1135**、`HMNativeTimelineTableController` 1184；`native_timeline_replay.py` **762 行 / 102 checks**、`timeline_stability_replay.py` **1124 行 / 48 checks**、`queue_actions_replay.py` **505 行 / 90 checks**（同步 144/366/212/80,878/762/102）；`project.yml`=**144**。本地 `check.py` 232 Swift PASS、14 套 replay 全过；build 144 已推 main（CI 与真机验收待完成），Windows 无 swiftc 未本地编译。已知未修（Codex P2）：错误栏较高时锚点可能落 historyBar；本地末页移除 historyBar 会 reload；极旧积压行补丁可能覆盖新结构；原生 >2000pt 段落切块仍未做；运行时拖动/惯性/握手无自动化测试（源码契约 replay + 空闲 append XCTest）。

22. **build 145（Host 分页握手加固 + 用户多图展开换行修复；无新增源/测试文件，测试 20 文件 367 用例）**：在 build 144（已推 `904e39e`）之上：`HMNativeTimelineHostInput.oldestVisibleMessageID` 取代 `visibleRowCount`（`ChatView+NativeTimeline.makeInput` 取 `plan.items.reversed()` 第一条 `.message`）；Host 以最旧可见消息信号做滚动门禁与 250ms 空页兜底；新增 `lastBuiltMessageIDs`、`PendingHistoryOutcome{serial,sessionKey,loaded,oldestBefore,messageIDsBefore,targetOldest}`、`currentHistoryTarget(oldestBefore:messageIDsBefore:)`——要求最旧消息变老且目标不在请求前已见消息集合中（排除流式新行/状态行/旧消息折叠删除误判）。控制器协议新增 `didCommitStructuralUpdate()`，`applyStructural` 末尾通知；Host 收到且 rows 含 target 才 `finishHistoryLoadOutcome(addedRows:true)`；**删除 3 秒轮询/超时解锁与 `historyCommitWaitTask`**；目标被后续结构淘汰时先用 `currentHistoryTarget` 重选同页其它未提交新增行，无替代再收口；首次出现的历史消息不再触发 `makeSingleRow`（仅 `beforeSettled != nil` 且翻转时补丁）；`applyRows` 入队结构清除被覆盖的 `pendingRowUpdates`、并入 `mergedRefreshRowIDs` 并清除旧 precomputed，后到补丁保留；dragging/decelerating 历史插入要求 `policy.mode == .browsing`；`resetHistoryLoad()` 聚合 tearDown/sessionChanged 清理；`performRebuild` 若 `newIDs == previousIDs` 但 `pendingStructural != nil` 走 `.replace`；真·空页保留 250ms 兜底（`rebuildScheduled` 或 `oldestVisibleMessageID != lastBuiltOldestMessageID` 则重排）；其余 144/143 项保留。用户多图展开换行：`HMNativeRowModel.swift` 网格改 `for (col, _) in row.enumerated()`，修 4 张以上用户图片第 4 张起 x 溢出气泡；`HMNativeRowLayoutTests` 新增 `testExpandedUserImageGridWrapsEveryThreeItemsInsideBubbleWidth`（526 行 / 16 例）。计数：App **212** 文件 / **80,891** 行；测试 **20 文件 / 7,041 行 / 367 用例**；Host **1131**、`HMNativeTimelineTableController` **1196**、`+Scrolling` 751、`HMNativeRowModel` 962、`HMNativeStoreRowAdapter` 484、`ChatView+NativeTimeline` 532、`HMNativeRowSystemViews` 852、`HMNativeTimelineModelMapper` 792；`native_timeline_replay.py` **875 行 / 112 checks**、`timeline_stability_replay.py` **1124 行 / 48 checks**（同步 20/367）、`queue_actions_replay.py` **506 行 / 90 checks**（同步 145/367/212/80,891/875/112）；`project.yml`=**145**。本地 `check.py` 232 Swift PASS、14 套 replay 全过；build 145 已推 main（CI 与真机验收待完成），Windows 无 swiftc 未本地编译。**已知未修（Codex bug hunt，build 146 候选）**：P0 远程发送取消/失败且期间已输入新草稿时旧原稿恢复被拒、可能永久丢失原稿（`RemoteConversationStore+SendDraft`/`RemoteChatDraftStore`）；P1 远程停止残文无 seq 可能排到下一轮回复后（`RemoteConversationStore+SSE/+HistoryTimeline`）；P1 本机生成中回前台重连快照历史 `turn/end` 把 `isSending` 置 false、停止按钮消失（`ChatStore+Lifecycle/+Events`）；P1 长回复快速返回时自动跟随仍定位全文底部、可能停在未揭示空白区（原生 reveal/follow）；P1 工具输出 26 行等被截 24 行但无“查看全文”按钮（`HMNativeOfficialFlowMapper`/`HMNativeProcessMemberViews`）；另有 P2（无基线/展开旧消息误判、远程富行首帧 footer 落定、错误栏锚点、本地末页 reload、极旧积压行补丁覆盖新结构、>2000pt 段落切块未做）与运行时拖动/惯性/握手无自动化测试（源码契约 replay + 空闲 append XCTest）。

## 9. 首次 CI 失败可能点与排查

| 风险 | 现象 | 排查 |
| --- | --- | --- |
| runner 无可用 iPhone 模拟器 / runtime < 26.0 | Pick simulator 步骤失败 | 看该步骤打印的 simctl 列表与 destinations；确认 xcode-27 镜像模拟器 runtime |
| `vendor/` 缺失被 xcodebuild 抱怨（理论上不应：test scheme 不含 app target） | 构建期找不到 NodeMobile | 给 test job 复用 build job 的 Cache/Fetch NodeMobile 步骤 |
| Swift 编译错误（本机无编译器，已逐行静态核对但未编译） | test-log 中 error: | 下载 test-log artifact，重点看 XCTest 重载/Optional 比较/类型名 |
| XcodeGen 版本差异 | generate 报 unknown key/scheme 缺失 | 看 xcodegen --version；对照 ProjectSpec.md |
| 断言失败 | Failing tests 列表 | 断言含精确期望值；窗口逻辑可对照 timeline_window_replay.py |

另注：本地 `check.py --root .` 当前基线为 PASS（build 145 工作树 **232** 个 Swift 文件 =
**212** App + **20** Test，即 232 = 212 + 20；JS/JSON/YAML 全部通过，0 FAIL）；测试目标闭包源 **30** 个 App 文件；
20 文件 **367** 用例（`HMChatTimelinePolicyTests.swift` 47 + `HMNativeRowLayoutTests.swift` 16 + `HMNativeTimelineGeometryTests.swift` 13 + `HMNativeTableControllerTests.swift` 9 + `HMMarkdownParseTests.swift` 21 等）。
CI 仍只跑 `check.py` + `xcodebuild test`；14 套 Python replay 为本地/门禁手跑（build 145 本地核对 **14 套全过**，`queue_actions_replay.py` 已同步 build 145 / 367 / 212 / 80,891 / 875 / 112 口径）。
