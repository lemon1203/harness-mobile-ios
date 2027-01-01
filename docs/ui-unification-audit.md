# UI 统一总审计与冻结规范 v1.14（UI frozen · build 135 修订）

> **最后更新 / 当前实现口径：build 142（2027-01-02）**：会话时间线内部渲染自 build 142 起默认改为**原生 UIKit/TextKit 固定高度行**（`HMNativeTimelineFeature.isEnabled` 默认 true，`HMNative*` 视图 + 翻转 `HMNativeFlippedTableView`），但 **v1.14 视觉、槽位、字号、间距、文案模板与交互规范完全不变**（正文 v1.14 规范全文保留，不重写）。build 141 flipped UIKit 路径仅作回退（`-legacyNativeTimeline`/`-legacyUIKitTimeline` 且 `useUIKitList` 开启时进入）；`-legacyTimeline` 同时关闭原生与 UIKit 列表，进入旧 SwiftUI `legacyMessagesArea`。原生路径尚未真机验收，CI 编译/XCTest 待最新推送。

> 注：§1–§4 的原始审计正文为 build 107 基线；其中列出的旧 HMDrawerOverlay / RemoteConnectionsView 等死代码已在 build 108 清理（保留原文作历史证据，当前事实以本文件修订段与 docs/source-map.md 为准）。

- 日期：2026-12-30
- 基线：build 107（`62c65bb`）
- **v1.1 修订（2026-12-30，对照 OpenCode `SessionView+Header.swift:317-432`、`SessionView+ComposerControls.swift:9-50` 后修正 v1 的槽位归属）**：v1 把「选择模型 / Agent 权限 / 轮次导航」放进右上「更多」菜单是错的——OpenCode 的「…」菜单只装**会话动作**（置顶/重命名/复制 ID/已读静音/Compact/Fork/Export/Media/Session Info/Archive/Delete），胶囊点开是**会话信息**，模型/Agent 控制在 **composer 控制行**（`+ / Agent chip / Model chip / mic / send`）。本版据此定稿：**胶囊＝身份与项目（+ 瞬时状态）**，**更多＝会话动作**，**composer＝生成控制（模式/模型/权限）**，**SessionInfoSheet＝信息与偏好**。详见 3.1.1 / 3.1.2。
- **v1.2 修订（2026-12-30，用户确认）**：新建会话（草稿）页**本机与远程共用同一张欢迎页**，模式/预设切换与工作区选择都在这张页上（设置里没有模式选择，也不再加一份）；远程接线插件已有 `agent-presets*` 与 `session/new(agentPreset)`（D 类），见 **3.1.4**。原「远程没有新建入口时先落本地草稿页」的过渡口径改为：双端同一欢迎页 + 首次发送落地远程会话 + 只读/离线/零工作区诚实禁用。
- **v1.3 修订（2026-12-30，用户反馈 + 对照 OpenCode `SessionView+Header.swift:344-432`）**：右上「更多」**用 SwiftUI 原生 `Menu`（系统弹出菜单 / Liquid Glass 外观）**——与 OpenCode 的 `Menu { sessionMenuItems } label: { Image(systemName:"ellipsis") } .menuStyle(.button)` 同构；**禁止再用自绘 `HMChatMenuCard` 小卡片/气泡卡片**（260pt 多行 hint 样式与 header 不协调，已否决）。原生 Menu 内用短 `Label` + `Section` 分组，不放说明副行；未来长菜单/子菜单（如导出格式）由系统 Menu 自带滚动/子菜单处理；危险操作（移入回收站/彻底删除）用 `role: .destructive`。胶囊点开 SessionInfoSheet 与菜单里的「会话信息」仍是同一个 Sheet（OpenCode 同款有意入口）。
- **v1.4 修订（2026-12-31，build 117/118；用户要求整个 App 统一、Kimi 审美把关）**：确立「入口彩色 tile + 大字」语言与共享组件/令牌，替代此前的灰阶 16pt 入口行：① **彩色 tile**：`HMIconPalette`（12 色 + provider FNV 稳定取色 + 未知 fallback `#6E6E73`）、`HMSettingsIconTile`（白 semibold + `color.gradient` + continuous 圆角）三档 **30/15/r8（入口行、根页无模型卡）、34/16/r9（供应商/官方卡）、48/22/r13（Hero 卡）**；详情选项行仍单色 `HMSettingGlyph` 16/22 列，根页/聊天/顶栏动作仍玻璃圆钮 + 单色图标。② **字号阶梯**：Hero 标题 18 semibold；设置 hub 17 regular；供应商/根页卡 16.5 semibold；选项/开关 16.5 medium；ControlBlock 16 medium；输入框 16 regular；Info 15.5；hub value 15 regular；副行/脚注 13.5 regular **textSecondary**（信息文字最低 secondary，textTertiary 只给装饰/chevron/占位）；chevron 13 medium；分组头 14 medium。③ **行高/内距**：hub 58、Option 58、Toggle 54/64、Info 52/62；sheet 容器 `HMSheetMetrics` **16/12/24/16/maxW640**；设置页 16/14/28/20/720；卡片 r22（分组）/r18（内卡/well/sheet 内卡 `HMMetrics.radiusM`）/r10（输入/小标签）；Hero 卡单列 26/20。④ **分隔线**：`HMSettingsDivider` `.row=46`（详情 22 glyph 列 14+22+10）默认、`.hub=56`（首页 30 tile 列 14+30+12）、`.control=14`、`.none`、`.exact`；详情页保持 46 不动，仅首页 hub 行间用 `.hub`。⑤ **sheet 顶栏**：导航式统一 leading 44pt `HMSheetCloseButton`（18 semibold xmark/accent/双层 Circle/plain/fixedSize/内置 Haptic；取消/关闭文字改为 × 并保留原 a11y 文案），trailing 只放确认/保存/操作；半屏自适应面板仍无关闭钮（下滑关）；沉浸式 viewer 右上 44 玻璃圆；导航式容器参数同上。⑥ **Hero 卡**：`HMSettingsHeroCard`（48 tile + 18 标题 + 14 副文 + 可空真实 Metric 行 + 状态行 minH46）用于扩展首页/配对扫码引导；`HMConnectionMonitorCard`（26/20、EKG）为数据页专属 Hero，登记为唯一 26/20 例外。⑦ **信息脚注**：`textSecondary` 13.5；`HMNotice` 保持 12 圆角；`hmSolidSheet` 0.72 画布暂保留，去留列入后续。⑧ 已套用：设置首页/详情共享组件、扩展 Hero、供应商卡、根页无模型卡、运行中图案页、3b/4/7（sheet/Form/配对）、线路延迟页（此前 Kimi Hero EKG 卡）。待套用：批 5 模式选择双端统一、批 6 欢迎页/图片预览/本机提示条、逐页验收表。
- **v1.5 修订（2026-12-31，build 120；Kimi 把关）**：根页/侧栏对齐彩色 tile + 大字号语言：① **来源行** 30×30 彩色 tile（本机 `laptopcomputer` 蓝、远程 `desktopcomputer` 靛）+ 标题 17（选中 semibold/未选 regular）、状态副行 14（本机就绪 6pt `success` 绿点 + 14 medium 绿字；远程延迟 14 medium monospacedDigit + 原分档色）；② **工作区行** `HMSidebarWorkspaceHeader`（本机/远程共用）：28×28 彩色 tile（r8/icon 14 semibold；真实工作区按名称 `HMIconPalette.providerColor(for:)` FNV 稳定取色，未分组/tray 恒 `HMIconPalette.gray`）、折叠 `folder`/展开 `folder.fill`、名称 16.5 medium textPrimary、计数 14 regular secondary、pin 12 secondary；③ **会话行**（`HMDrawerRowView`）无图标纯文字 16.5（当前 semibold/有状态 medium/普通 regular/归档 regular tertiary）；当前会话 `accentSoft` r10 底 + 3pt `accent`（ink）左胶囊竖条；运行环/未读/attention/删除进度/长按菜单保留；④ **节标题**：「工作区」/置顶组头统一 **15 medium textSecondary + `.isHeader`**，pin 12 + 计数 14 regular；⑤ **对齐**：`HMSidebarRowLayout`（左 12 + tile 28 + 间距 10 = 50pt）——工作区名与会话标题统一 x=50，会话行内 contentLeadingInset=28（18pt 运行环落在 tile 下方 gutter 不压竖条）；`HMSidebarEmptyHint` 14 regular secondary；⑥ 来源选中 `surfaceMuted` r10 + isSelected；底部两簇玻璃胶囊保持玻璃+单色（动作不彩色）；会话页：草稿条等底部列高度变化 → `ChatBottomFollow` roomShrankOnly + 48ms `force` 观察器在跟随中自动补滚、读历史不拉回；回到底部按钮滚动中 `isTimelineScrolling` 隐藏且不可点、停稳 0.15s 淡入；单条消息页脚「本轮用量 X tok」、底栏「会话 X tok」；标题/副标题 `.lineLimit(1)+.truncationMode(.tail)`、头部三控件间距 10。
- **v1.6 修订（2026-12-31，build 121）**：视觉批 6 收尾：本机提示条迁共享 `HMNotice(onClose:)`（原删除/新建失败 warning=琥珀、成功 success=trash 图标、6s/常驻/token 保留；自绘 14 圆角 banner 删除）；欢迎页模式/工作区胶囊与建议 chips 统一为 44pt 玻璃交互胶囊（`HMGlassCapsuleModifier(interactive: true)`，14 medium），picker 圆角 22（`HMMetrics.radiusL`）/maxW 300/行高 44/行标题 16.5 medium/节头 15 medium secondary/空态 14 secondary/禁用 chips 0.4 透明；图片预览关闭钮 44（`HMGlassChromeButton`）+ 4 处反馈动画 reduceMotion。发送行为作用域（非视觉、写入口径）：统一设置 / 本机、远程分开（独立于会话显示作用域）；统一=本机引擎 `ui-conversation.busyEnter` 镜像；分开=本机引擎 + App 本地远程偏好独立保存（切回统一再切分开仍恢复）；远程通过 `session/send mode=queue|steer` 下发、不改电脑端 DSH 设置；未支持宿主不承诺自动隐藏（真实口径）；composer 在 `store.isSending && supportsBusySend` 时显示既有「插话/排队」chip 与 `pendingBusyStrip`；busy 发送在途 `busySendInFlight` 时主按钮显示 Stop（`isSending && canStop`）或 44pt 进度占位。**预留槽位（Capability-gated，功能未接前不渲染、不放假数据）将在 v1.7「UI frozen」写入：审批卡（ApprovalSheet 结构）、Goal/Todo 条（bottomColumn 顺序）、子代理过程行/列表入口、排队条编辑；本地已有 ApprovalSheet/GoalBarView/TodoPanelView 随 122 全 App 验收对齐。**
- **v1.7 修订（2026-12-31，build 122，UI frozen）**：Kimi 全 App 逐页终审（P0=0）后的冻结批完成：① **批 5 模式/预设选择双端统一**为 `HMPresetPicker`（原生 sheet + inline 标题 + leading `HMSheetCloseButton`；tile 30/15/r8、spacing 12、行高 56、`.hub` 分隔 56、标题 16.5 medium、副行 14 regular secondary、唯一 ✓ + broken 单 HMBadge「不可用」、空目录诚实加载/错误/空态不再假回退 standard；本机走 `ChatDetailSheet.mode` `.sheet(item:)`、远程 `$showModeSheet`；删旧 `HMChatModePanel`/`HMPresetModeSheet`/`PresetPickerSheet`）；② **聊天区对齐**：`ApprovalSheet`（删双标题、48/r13 图标块、`HMButtonStyle(.primary/.destructive, 50)`、操作区 `safeAreaInset(.bottom)`、错误 `HMNotice(.error)`、padding 16/12/24、`.interactiveDismissDisabled(true)`）；`GoalBarView`/`TodoPanelView`（r18、22 图标槽/间距 10/左右 12（文字 x=44）、中文 phase、15 medium 标签、只读不画 checkbox）；`GoalActionSheet` 写操作按 `capabilities.canEditGoal` 门控（只读 `HMNotice(.info)`，编辑框 16/r10）；`errorBanner`→`HMNotice(.error,onClose:)`；`pendingBusyStrip`（r18 surface、minH 54、22 槽、14 medium/14 regular、去装饰图标、门控加 `supportsBusySend`）；**`busyModeChip` 挂回 composer**（`canSendBusy` 时显示；忙发时尾部 `[busyModeChip, Stop(当 canStop), 忙发发送]` 并暂隐占位 mic，`busySendInFlight` 分支不变）；`QuestionSheet`（HMSheetMetrics、选项内卡 r18、标题 16.5 medium/副文 14、输入 16/r10 field、错误 `HMNotice`）；`NewSessionWelcome` `.pickerCard` 条件 `activePicker != nil`（修受限草稿点工作区胶囊无反应死角）+ broken 预设行 0.55；`ImagePreviewView` 关闭钮移至右上；③ **设置/根页/杂项对齐**：`HMSettingsStatusNotice` 改 `HMNotice(onClose:)`（去游离 ×）；`HMSettingsToggleRow` 原生带 label Toggle（VO 单焦点）；`HMSettingsInfoRow` 加 `valueLineLimit`（默认 1；多行允许换行，当前 0 调用、预留）；`HMNotice` 关闭钮 26 视觉/44 热区；`showsModelSetupCard` 加 `source == .local`（R01）；本机 orphan 组名统一「未分组」、搜索隐藏 0 会话空壳；`HMRootHeader` 状态文字 secondary、去双 Divider；线路页旧小字/热区/间距对齐；`RemoteAddWorkspaceSheet` profileCard 30 靛 tile、分隔 44、tertiary→secondary；`WebSearchSettingsView` 内卡 r18、44 热区、输入 16；`ProvidersView` 去系统行分隔线/重复计数/44 玻璃加号、删除结果改 `HMNotice`；`ProviderEditorView`/`ModelConfigView` 去嵌套 `NavigationStack`；`FetchModelsView` 关闭钮/卡 r18/字号/失败重试；`TurnNavigation`/`SessionDeleteConfirmSheet`/`TrashPurgeConfirm`/`ComposerAttachmentSheet` 关闭钮→`HMSheetCloseButton`、卡 r18、字号升；`StatsOverlayView` 分隔线 48/29、脚注 14 secondary；`WorkbenchView` 隐藏未接入「改动」tab；`SessionInfoSheet` 移除未读/压缩/导出 3 个假占位 tile（保留置顶/静音/分叉快捷入口 + 真实行，常规字号 tile 网格改为 3 列）。④ **本文 §6 写入 Capability-gated 预留槽位规范**（审批卡/Goal/Todo/子代理/排队条），§7 现行令牌表，§8 已知 P2 豁免清单；自 build 122 起进入 **UI frozen**。
- **v1.8 修订（2026-12-31，build 123，UI frozen 后的 bug/一致性修订）**：① **本机助手回合尾部按官方 DSH Web 单行**（`MessageIconActions`/`TurnUsagePanel`/`TurnTailNodeView`）：复制线框图标（16pt glyph，44 热区经负 padding 不撑布局）→ 数据库用量 pill（`cylinder.split.1x2` 15pt + 宽屏文案「用量 X tok」/ 窄屏 ≤480 仅图标；点开「本轮用量」详情 sheet，只展示真实 `totalTokens` 与时间）→ 时间（今天 HH:mm / 同年 M月d日 HH:mm / 跨年 yyyy年M月d日 HH:mm）；视觉行高 28（`HStack spacing 12` + 上下 6）、首 glyph 与正文左缘对齐、无底板/玻璃圆；旧「本轮用量…」独立行与下方复制的 44 行删除；sheet 用快照（`usageDetailItem`）挂稳定 `assistantMessage` 层。**远程 `ConversationMetadataFooterView` 尚未按此对齐**（仍 metaLine 文本、无复制按钮）记 §8。② **生成中可随时改模型/权限**（对齐官方 Web：ModelSelect/PermissionSelect 只在 locked 或自身请求在途时禁用）：composer `modelChip`/`permissionChip` 不再因 `isSending` 禁用；`ModelPanelView` 模型行/列表行/推理档位滑条不再因生成中禁用；`ChatStore.selectModel`、`RemoteConversationStore.selectModel`/`setRemotePermission`、`RemoteChatView.remotePermissionBlockedReason`/`loadRemotePermissionIfNeeded` 去 `isSending` 拦截；本机/远程权限/模型 RPC 若被宿主拒绝则走真实错误（不伪造成功）；切换对后续发送/下一轮生效（宿主决定是否即时采用）；**agent 预设与团队协作开关保持生成中禁用**（preset 仅空白会话可换，team 不放开）。③ **模型面板作为 SessionInfoSheet 子 sheet**（与权限一致）：`HMSessionInfoSheet.modelPanel: AnyView?`（父层传 `ModelPanelView`）；点模型行立即弹出（不再先 dismiss 信息页 + 0.35s 延迟）；关闭回信息页，再关回聊天；`modelPanel == nil` 保留旧 follow-up 兜底；权限子 sheet 不变。④ **助手尾部空白/键盘/冷启动/上滑加载更早** 属 bug 修复：`ChatOlderLoadGate`（仅 `.interacting` 武装、`.idle` 后一次）、锚点行残差收敛（KVO 首遍 + screenY 收敛）、首屏 reveal 贴底（6×40ms）、minHeight 帧非空底对齐 + `.alignment(.bottom)`、视口变高/拖动收键盘 `.idle`/内容收缩补滚、`ChatLoadOlderTrigger`/`ChatAutoOlderPageTrigger` 受控、trim 门 v2、Markdown 表格确定性列宽；`MessageBubble` 今天/跨日不做午夜自动刷新（§8）。
- **v1.9 修订（2026-12-31，build 124，bug/体验修复）**：① **助手回复/尾部可见性**：`hideNonFinalReplies = collapsedCompleted && (!switchOn || folded == .final)` 保持设置页契约（关「显示工作过程」只保留最终回复；「收起后显示的回复」选择器关开关时仍 disabled）；但最终回复选择改为 **footer/turn-tail 行（`isTurnTail && footer != nil`）→ flow `finalReplyID` → `assistantIDs.last`**，折叠时永不返回空集（仅 assistantIDs 空交 user-anchor）；隐藏行不再进 `ForEach`（不再贡献 16pt flowGap 空白）；`drawnIDs`/`syncDrawnRows`/`drawnKey`（加 `visibleKey`）/`pinsToBottom` 只用可见行，旧隐藏行 extent 丢弃；上滑锚点优先渲染范围首条可见行（`window.first` 被隐藏时退回 observeGrowth 兜底而非误收敛）；`renderRangeClosingTurn` 按 **turn** 收尾（interleaved/steer user 不截断，下一轮或全 nil 回退 role）；snapshot 预计算 `turns`/`isUserRow`/`footerRowIDByTurn`。新 `ChatOfficialVisibility.swift` + `DevChecks/official_visibility_replay.py`（76 checks）。② **冷启动恢复门控**：`ContentView.isRestoringLastChat`（`!didAttemptRestore` / `localRestoreInFlight` / `remoteRestoreInFlight` / `destinationRestoreInFlight`）为 true 时只显示 `LaunchStatusView(restoringLastSession: true)`「正在恢复上次会话…」，不先渲染 `localDraftPage`；恢复结果/失败/无记录后一次性进真实会话或草稿页；通知点击冷启动置 `destinationRestoreInFlight`；恢复触发器仍在外层 Group 不死锁。③ **根级 sheet 关闭手感**：新 `Root/HMRootSheetHost.swift`（`HMRootSheetState` + 仅观察 sheets+registry 的轻量宿主）把「网络线路 / 新建工作区」两个 sheet 从 `ContentView` 状态迁出；`ContentView` 新增 `RootRuntimeHandle` 引用盒（`healthProbeTask`/`autoSelectTasks` 移出 `@State`），关闭判定帧与 `onDismiss` 零 `@State` 写入 → ContentView 不重算、`HMHalfDrawerContainer` 两个 hosting `rootView` 不重设；线路页关闭动画期间保留 `presentedLinesProfileID` 内容、`isDismissing` 暂停 EKG/取消测速/停 2s 探测，`onDismiss` 再重启并补 `autoSelectHandled`；子 sheet（胶囊 SessionInfoSheet / 权限 PermissionPickerSheet / 模型 ModelPanelView）审计：无根级 rootView 重设，但加 `EnvironmentValues.hmSheetDismissing`（新 `HMSheetDismissState.swift`，默认 false）在关闭中冻结动态 detent 回写并暂停信息页 30fps 运行环；打开时行为不变。④ 本机助手回合尾部 v1.8 单行保持；**远程 `ConversationMetadataFooterView` 仍待统一（build 125）**；长回复跨块打字机、运行状态行官方间距/分割线、午夜刷新列 build 125（§8.3）。
- **v1.10 修订（2026-12-31，build 125，打磨批）**：① **长回复跨块全局顺序打字机**：`HMStreamRevealQueue`（`HMStreamReveal.swift`，纯逻辑）所有可揭示单元共享一条全局字符流（`received`=全部可揭示字符总数、`revealed`=全局已揭示数；backlog=received−revealed）；单元进度 `hidden/revealing/complete`；游标前 complete、当前 `HMStreamRevealText` 逐字（hold 保全文布局）、之后不渲染；列表每行/引用/标题随游标顺序揭示；代码块/表格/分隔线为原子单元（charCount=0），`revealed >= startOffset` 才 0.18s 块淡入（不提前不跳过）；`finish` 跨块按全局 backlog 定速排水（复用 `HMStreamRevealPolicy` 未改速率/首帧/attach 120 尾 2/maxLag 1.5s/20k·120s）；游标按 `Anchor(id,intra,start)`/`currentAnchor`/`mappedRevealed`/`policy.reanchor` **锚定单元身份**（重分类保留单元内进度/被替换回落旧边界/新单元从 0）；0 字单元先 hidden 再 complete；`HMStreamRevealBox` 队列 `sync/frame/onBoundary/onFinished` + `settledEdge/consumeSettledEdge`（body 级 snap 如 reduceMotion/非尾条/revealID 也触发 `onRevealSettled`）；`HMMarkdownText` 游标渲染 + `makePlan`（inline 缓存量字符）+ `onRevealSettled`（非流式且无未揭示字符时 async 回调；onAppear/onChange isStreaming/revealTick/reduceMotion/streamTailMessageID/revealID）；离屏 snap 仅当前揭示单元。**footer/复制等排水完成才显形**：`MessageBubble` footer/copy 容器从 `!isStreaming`（完成帧）起渲染并占真实高度，仅 `revealSettled` 控制 opacity/allowsHitTesting/accessibilityHidden（排水期不可见不可点但占位，完成帧 hold 清除不再先缩后长）；`@State revealSettled` 初值 `!isStreaming`、isStreaming→true 重置、空文本收尾 true；单实例同 id（121 P1）保留。`MarkdownTable.swift`（167 行）从 `MarkdownView.swift`（1186→1192）纯移动表格 helper；`markdown_table_replay.py` 改扫描路径；`HMStreamRevealTests` 24→45（全库 180）；新 `DevChecks/stream_reveal_replay.py`。② **助手回合尾部统一（本机/远程同一套）**：新 `AssistantTurnFooter.swift`（182 行）`HMAssistantTurnFooterConfig(footer,showsCopy,copied,onCopy)` + `HMAssistantTurnFooter`（官方单行：复制 15pt glyph 44 命中负 padding → `cylinder.split.1x2` 用量 pill（`totalTokens>0 && usageDetail==.detailed`；>480 显示「用量 X tok」/≤480 仅图标）→ 时间；12 间距/上下 6/行高 28；`footer==nil && showsCopy` → copyOnlyRow 不伪造 Date）；`TurnUsageDetailSnapshot/TurnUsageDetailSheet(130pt；只真实 totalTokens/time)/hmFormatMessageClock` 迁入；本机 `MessageBubble`（140 行）薄包装委托（保留 125 footer 占高/opacity 门控与 revealSettled）；远程纯文本尾行走 MessageBubble 自动共用，富行尾行在 `ConversationRows.swift`（751 行）改同一 `HMAssistantTurnFooter`（`ConversationRowView/Host/MessageRowView` 可选 `footerConfig` 默认 nil 透传；`ChatView+Timeline` 构造 config：`message.footer` 真实 totalTokens/time、`showsCopy`=正文 trim 非空、`copied`=`copiedMessageID==message.id`、`onCopy`=`copyMessageText(message)`（UIPasteboard 写完整正文、Haptic.success、1.6s 复位、a11y 已复制回复/复制回复）、`usageDetail=settings.usageDetail(for: activityDisplayBackend)`；仅 `isTurnTail && !isStreamingMessage` 挂载）；旧 metaLine 的 usageText/timingText/modelText/lifecycleText 在助手回合尾行不再显示（非尾 metadata 行保留旧 metaLine）；两端详情 sheet 只真实 totalTokens+时间（要远程 input/output 分列需跨端扩展数据模型，记 §8）。③ **RunningStatus 官方对齐**：`OfficialRunningStatusView` 文字 12*scale + lineSpacing(8)、glyph16/spacing6/`minHeight:32` hold 保留；新 `showsDivider` → overlay 0.5px `HMColor.hairline` offset -4（间距内不占高、禁命中、a11y 隐藏）；`ChatView+Timeline` running 行 `.offset(y:-4)`（VStack 16→视觉 12、布局仍 32）；`runningShowsDivider`（`timelineRowsContent` 计算）：无可见行→`liveActivityAbove`；`role != .user`（assistant/远程 `.tool`）→ true；`role == .user && context.isUserAnchor` → `showPrefix || showHeader || liveActivityAbove`（实时「正在调用工具」组折在 user 行内也亮线）；纯 user/关显示工作过程→无线；hold 整行 opacity 0 含 overlay 隐藏（不留孤立线）；`completionAddsTrailingReplacement` = assistant+isTurnTail+(footer!=nil || trim 文本非空)（纯空白无 footer 保留 hold）。④ 复核：reviewer-52（打字机初审 2 P1 → 修 → 通过 P0/P1=0）；reviewer-53（尾部统一+RunningStatus 初审 1 P1 → 修 → 通过 P0/P1=0）。⑤ P2：~~首包非空 >120 仍 attach 尾 2~~（build 128 已取消 attach 尾 2、build 134 删除 attach 常量）；游标锚点被替换且前序同时缩短的极端 fallback；远程尾行不再显示 timing/model/lifecycle/input-output 明细；`MessageBubble` 午夜刷新未做（§8.3）。
- **v1.11 修订（2026-12-31，build 127，设置页/过程展示完全对齐官方）**：① **设置页·会话显示**：行顺序 会话显示作用域（app 自有，保留）→ 显示工作过程（app 自有开关，保留不删）→ 工作步骤展示（副文官方「选择希望看到多少工具调用细节」+ 四档语义）→ **工作步骤收起时机**（新行；分段 官方「回答结束后」/「下次有新消息时」，subtitle 官方「选择何时自动收起工作步骤」；统一/分开持久化 `collapseTiming`）→ 收起后显示的回复（副文官方「工作步骤收起后，保留哪些助手回复」；**mode == .verbose 时隐藏该行**，对齐官方 `TranscriptViewRow`）→ 性能与用量（组名改官方「性能与用量」，说明「选择性能与用量信息展示的详细程度」；选项仍 简洁/详细、默认 detailed）。沿用既有 `HMSettingControlBlock` + `HMSegmentedPicker` 冻结样式，无新视觉令牌。（v1.12 起在「性能与用量」之后新增「网页链接」行，见 v1.12 修订 ⑥）③ **长回复打字机（build 127）**：揭示中的单元只按「已揭示前缀」布局（`Text(box.prefix(of:revealed:))`，字符边界缓存），未揭示文本不再占位、逐行长高；`HMStreamRevealText` 揭示分支不再用全文 TextRenderer/零宽 hold；正文/列表行/引用一致。② **四档语义表（官方 `presentation-policy.ts`）**：

| 档位 | foldCompletedTurns | stepGrouping | liveProcessDetail | settledReasoningPreview | programCallsOpen | 行为 |
|---|---:|---|---:|---:|---:|---|
| 简洁 compact | true | collapsed | false | false | false | 恒分组（运行中也显示组头）；组头仅运行标签、无实时详情；折叠思考无首行预览 |
| 标准 standard | true | collapsed | true | true | false | 恒分组；运行中组头 `label · runningDetail`（空 detail 不加）；已结算思考「思考 · summary」 |
| 详细 detailed | true | history | true | true | false | 运行中与「下次有新消息时」延迟期平铺（无组头）；历史轮次分组；运行中组头实时详情；已结算思考预览 |
| 完全展开 verbose | false | none | false | true | true | 无组头全平铺、不整轮收起；折叠思考保留首行预览；programCallsOpen 仅作用于 ui-tool 程序调用（subCalls），移动插件无该数据 → N/A 不造假 |

- **v1.14 修订（2027-01-01，build 135）**：**① 打字机速度设置（在 v1.13 ① 全程匀速基础上把速率改为运行时档位，默认仍 18；单帧 ≤1 字/hardLag 等语义不变）**：会话显示页「网页链接」之后新增分组「回复显示」→ 行「打字机速度」（副文「对话流式回复的逐字显示速度」），沿用 `HMSettingControlBlock` + `HMSegmentedPicker`，四档 慢 / 标准（默认，18，等同 build 134）/ 快 / 直接显示；分组 footer「仅影响流式回复的逐字显示；开启“减弱动态效果”时始终直接显示；修改立即生效。本机与远程共用，不修改电脑端 DSH 设置。」；全局设置（不随本机/远程作用域分开），key `harness-mobile.settings.typewriter-speed.v1`；「直接显示」档走 `effectiveReduceMotion = reduceMotion || instant` → snap 立即全文、不逐字不挂 30fps 时钟；改档立即生效、不重置揭示游标/首帧基准；无新视觉令牌。② **上滑历史加载无缝化**：删除「还有 N 条更早消息，继续上滑展开」阻断提示与整行 loading 文案；加载中仅 `HMOlderLoadingRow` 36pt 小 spinner、无内容占位 32pt；远程顶部保留 11.5pt 纯文字「加载更早的消息」小按钮（+ 下拉松手）为辅助入口、28pt armed 小胶囊；只有服务端明确 `hasMore == false` 才显示「已经到最早了」轻文字；错误卡 + 重试、锚定/不自动加载规则保留。`ChatOlderLoadGate`：`.interacting` 武装、`.decelerating` 保持、`.idle`/`.animating` 解除；一次触发只进入约 160ms 冷却、不解除武装，冷却后仍 near && armed 可连续展开下一段（无需新手势、不要求 `.idle`）；远程到已加载头部自动续页，成功后立即向上展开新页紧邻锚行 16 行再 restoreAnchor/compensate（窗口仍有界 48 行）；静置不会自己把历史铺完，到 `hasMore=false` 可展开到 `ids[0]`。③ **网络线路页精简**：`RemoteNetworkLinesSheet` 去掉每行「手动固定」「切换」按钮 → 整行/单选即选择（离线灰显不可选）；右侧只显示延迟或离线状态；✓ 仅表示用户选择、「使用中」徽标 + 左侧竖条仅表示当前实际在走线路；底部文案精简为「✓ 为所选线路；「使用中」为当前实际线路。」；自动行原说明保留；a11y 同步。④ **添加内容页按 sheet 规范统一**：`ComposerAttachmentSheet` 改原生 sheet 表面 + inline 标题 + leading `HMSheetCloseButton`；`HMSettingsGroup` 分组、`HMSettingGlyph` 22 槽/标题 16.5 medium/副文 14、`HMSettingControlBlock` + `HMSegmentedPicker` 图片质量、斜杠命令组、14pt regular footer 且不再被 home indicator 裁切；顺序 添加附件（拍照 → 相册 → 文件）→ 图片质量 → 斜杠命令 → 底部说明；功能/入口/文案语义不变，去掉旧 11.5/13.5 小字与 r14+描边内卡（§8.5 该项关闭）。⑤ **权限 sheet 空态**：`PermissionPickerView` 空态按真实状态显示——加载中「正在读取远程权限…」、失败/被门控跳过「暂未获取到权限选项：<真实原因>」、都无则中性说明；不再显示「请确认引擎已就绪」误导死文本；沿用既有行胶囊样式/槽位。远程权限加载恢复：门控退避 0.5/1.5/3s，状态恢复/生成结束/打开面板触发，成功后停、真实失败不自动循环；`RemotePermissionSupport` 轮询 20×200ms=4s；诊断写入每次尝试/跳过/空结果原因。⑥ **根页运行环 live 同步**：行运行态 = 列表快照 `row.running` || 聊天页实时上报的 `liveRunningSessionIDs`（`onRunningChange`→`setLiveRunning`，仅值变化发布）；离开会话仍在跑保留、权威 `reconcile` 清理 stale；归档行运行判定同口径；不改变槽位/尺寸。⑦ **归档列表韧性**：移除主列表上方全宽 archived 警告；瞬时失败保留上次成功归档数据、不 partial、600ms 静默重取 archived 一次（`retryArchivedList`/`isRetryingArchived`）；仅「已归档」筛选且确实无可用数据时在归档区域显示真实原因 + 重试；权限不足仍明示。⑧ **性能修复不改视觉槽位**：`HMDrawerScrollGate` 拖动期只停底层 UIScrollView pan 并只恢复自己关的；`HMDrawerHosted`/`HMDrawerHostedBox` Equatable 宿主盒 + `HMDrawerSurface` 子视图手势（根 body/rootView 不逐帧重设）；`HMRootSheetDismissFlag`/`HMRootSheetRuntime` 引用盒关闭判定帧零 `@State` 写入，新建工作区在途回写在 dismissal 后短路；抽屉打开延迟一次 `refreshListQuietly`、根级 sheet 开合停/重启健康探测。视觉位置/尺寸/颜色/文案不变。⑨ **build 135 无新增视觉令牌/图像**；v1.13 仍为前版（打字机全程匀速/深链/纯拆分），v1.12 排队条动作、v1.11 设置页/过程展示等历史条目保留。⑩ **远程 Goal/Todo 投影接入既有冻结槽位（无视觉变更）**：`session/projection` 整帧 + `/session/stats` projections 基线 + `/session/goal`（pause/resume/edit/clear，无 complete）接入；`.aiHubWritable.canEditGoal = true`；`GoalBarView` / `TodoPanelView` / `GoalActionSheet` 复用（组件未改，槽位/样式/文案不变），只读连接仍不显示写入口。
- **v1.13 修订（2027-01-01，build 134）**：**① 打字机全程匀速（取代 v1.12 ⑧）**：`HMStreamRevealPolicy` 固定 `baseRate=18` 字符/秒，流式与收尾排水统一（不再按 backlog/elapsed 提速、不再冲 60）；新增 `maxCharsPerFrame=1`、`maxCarry=0.999`（单次 advance 最多 1 字，掉帧/低帧率也不跳）；`maxStep=0.1`、`resumeGap=0.5`、`hardBacklogLimit=20_000` 保留，`hardLag` 120→600（仅排水阶段起算）；删除 `maxRate`/`maxLag`/`drainTarget`/`drainMaxRate`/`attachThreshold`/`attachTail`。首帧只建基准/首次观察从 0/历史·reduceMotion·换消息 snap/restart/两拍 sync/原子块/前缀布局等语义不变。**无界面槽位/视觉变化。** 已知取舍：排水同样 18cps 不加速——积压大时正文与页脚/复制按钮会延后（可离屏/切减弱动态立即对齐）；`hardLag` 600s 仅作极端兜底（积压 >10,800 字且排水满 600s 才整块对齐）。② **Bark 通知点击深链**（非新界面）：App 解析 `harnessmobile://session?id=<sessionId>`（`HMSessionDeepLink`）→ 依次在当前远程档案、其余已加载远程档案、必要时补加载后定位会话，复用 `openRemoteNotificationDestination` 直达；找不到/离线/未配对安全降级为打开 App；冷启动 pending、与通知点击并存时深链优先；就绪后到达的通知点击仍可接管（以最新一次导航 token 为准）；本机会话不匹配。③ **纯结构拆分**（无界面变化）：`ChatView+Timeline`/`ChatView+Composer`/`RemoteConversationStore+ProcessTimeline` 各拆出职责文件；`ContentView` 增加深链路由与导航 token 守卫，视觉/槽位不变。
- **v1.12 修订（2027-01-01，build 133）**：**远程排队条接真实队列与动作（`session/queue` + `session/queue/update`）**，沿用 §6.5 冻结槽位/行视觉，不另造皮肤：① **能力位**：`AgentCapabilities` 新增 `supportsBusyQueueCancel`（撤回 remove）与 `supportsBusyQueueEdit`（编辑 edit + 提前插话 steer）；`.aiHubWritable` 两者 true，`.aiHubReadOnly`/`.localDSH` 默认 false（能力位速查 §6.6 同步）。② **数据/对账**：`RemoteConversationStore` 解析 `session/queue` 帧（`{type, sessionId, items}`，插件 `queueItems` 形状 `{id, placement, message:{id, content, source?, clientMessageId?}}`）；仅 `placement == 'queued'` 进入排队条（`steering` 是 next-step 回执，不进条）；文本取 text 块拼接（剥照片说明行），投递身份取显式 `clientMessageId` 或 `source.rpcId` 的 `mobile:` 前缀；命中本地 optimistic `pendingBusySends` 时消费本地项，由权威队列项取代显示/操作（不重复）；含图片/未知块的项不提供编辑（宿主 edit 仅接受 text 块，避免编辑丢图）；resync 清空队列并作废在途动作令牌，重连后由最新 `session/queue` 帧权威重建。③ **`pendingBusyStrip`**：本机/远程仍共用 bottomColumn 第 6 槽（门控 `supportsBusySend && (本地 pending 非空 || 权威队列非空)`）；实现迁 `HMBusyQueueStrip`，行仍 r18 surface/22 glyph/14 medium+14 regular/minHeight 54/无装饰尾图标。本地无 host itemId 项保持只读；远程 queued 项在**实时流在线**（无重连/异常提示）且能力位允许时，在文字列下方追加行内动作：`编辑`（accent 胶囊，仅纯文本项）／`提前插话`（accent 胶囊，仅 `isSending` 运行中）／`撤回`（danger 胶囊）；小胶囊 28 视觉 + 负 padding 扩 44 热区，不撑行高。④ **编辑/操作反馈**：编辑在本行内展开（标题「编辑排队消息」、16 regular/r10 `HMColor.field` 预填当前文本、`取消`/`保存`、1...5 行）；保存中禁用输入/按钮并在按钮内显示进度；撤回/插话在途该行显示 `ProgressView` + 「处理中…」，其余项动作禁用；成功后按 `accepted` 本地先更新再由权威帧校正；失败写统一错误横幅并保留真实原因（插件对宿主错误统一 HTTP 400 + `error.code`：`session/queue-item-not-found` 移除该行并提示已不在队列、`session/steer-unavailable` 保留该行并提示当前回复已结束/不接受插话、`session/attachment-invalid` 提示编辑仅支持纯文本；403 降级只读并提示；404/其它 HTTP 透传真实文案；5xx/408/网络/响应不可解码按「结果尚未确认」，保行、不判成功）；不支持或未连接时操作区整段不渲染，不画假按钮。⑤ 不新增视觉令牌/页面；排队条子批仅动排队条相关文件与能力位/协议。⑥ **网页链接（build 133）**：会话显示页「性能与用量」之后新增「网页链接」分组一行「网页链接默认打开方式」（副文官方「对话中网页链接的打开位置」；`HMSegmentedPicker`「应用内侧边栏」（默认，官方 sidebar）/「默认浏览器」；`AppSettings.linkOpenMode`，key `harness-mobile.settings.link-open-mode.v1`；本机/远程共用、不随作用域分开）；`HMMarkdownText` 挂 `.environment(\.openURL, OpenURLAction)` 仅接管 host 非空 http(s)：应用内侧边栏→原生 sheet `HMInAppBrowserView`（`SFSafariViewController`，系统 Done/下滑关闭），默认浏览器→`UIApplication.open`，其它 scheme 系统默认、无 host 丢弃；提问卡/媒体页链接列表暂未走此设置。⑦ **打字机逐字块去 arrival fade（build 133）**：`HMMarkdownText.renderedBlocks` 仅原子块 `.table/.code/.rule`（isRevealable=false）套 `HMBlockArrivalFade`（opacity 0→1 + 2pt offset，0.18s）；prose/list/quote 直出不淡入不移位、不进 arrival tracker（去掉「两个模糊的字 / 下一行跳 / 挤深度求索」）。⑧ 默认节奏（build 132）：baseRate 18、maxRate 30（≤1 字/帧@30fps）、drainTarget 3.0s、drainMaxRate 60。（**已被 v1.13 ① 取代**：全程匀速 18cps、每帧硬上限 1 字，maxRate/maxLag/drainTarget/drainMaxRate 已删除）
- **build 126 bugfix（不升规范版本；无视觉规范变更）**：纯过程助手行（空正文/无图/非流式/无 turn-tail footer）不渲染且不占 16pt flowGap（对齐官方 `AssistantMarkdown` 纯 tool-call 行 return null 与 hidden/`[data-chat-empty]` 的 `margin-top:0`）；助手消息图片只渲染正文 image 块 + unavailableImages，工具结果图不再进消息图片。
- **build 136 容器/性能注记（不升规范版本；无视觉变更）**：① **容器**：时间线渲染容器由 SwiftUI `ScrollView` + 有界 48 行双向窗口/16 行分段/trim/向下停稳展开/16ms 锚点轮询，改为 **UIKit 非倒置 `UICollectionView`**（`HMChatListViewController` + compositional list `.estimated` + diffable data source + `UIHostingConfiguration` 自撑开 cell），全部已加载可见消息进数据源、无逻辑窗口/裁剪；隐藏的官方行仍不进 items、不占行距（build 124/126 口径不变）。行内容仍是既有视图（`ChatTimelineRowContentView` 等价移植 `MessageBubble`/`ConversationRowHost`/`OfficialFlowItemsView`/`ActivityBlock`/`OfficialRunningStatusView`/`ChatRemoteOlderHistoryBar`/emptyState），**视觉槽位、文案、字号、间距（flowGap 16 / turnGap / topGap 16·20·24）、圆角、分隔线、热区、材质令牌全部不变**；不新增页面/槽位/设计令牌。② **顶部**：本机自动预取仍保持旧的透明占位（`ChatRemoteOlderHistoryBar(showsManualLoad: false)` 渲染 32pt `Color.clear`，不新增按钮）；远程顶部 bar 与旧一致（11.5pt 手动「加载更早的消息」按钮/下拉松手/28pt armed 小胶囊/「已经到最早了」轻文字/错误卡+重试，build 135 口径）。③ **行为等价**：25pt 底部跟随/回底/发送/初始贴底/短内容贴底/键盘 inset/`-legacyTimeline` 回退与旧同一视觉与交互；行/过程组/活动/图片展开状态外置到 `HMChatRowDisclosureStore`、流式 revealBox 按消息 UUID 复用，只影响 UIKit cell 复用（展开不丢、逐字不重播），不改变任何视觉呈现；`HMChatTimelineFeature.useUIKitList` 默认 true，`-legacyTimeline` 回退旧容器（两路径遵守同一规范）。④ **纯性能（无视觉变更）**：Markdown 非揭示/已落定快速路径（不 `makePlan`/不构造揭示单元/不 `revealBox.sync`；`RenderCache` 按 text+fontScale 缓存渲染项与 prose 组合文本）、流式中间版本不写 2MB 全文缓存（落定补写、增量环照旧）、`ChatTimelineRenderSnapshot` O(1) 索引、plan 缓存 key 纳入 `processActivityRevision` 等，只减少重算/重解析，不改变字形、行高或时机语义（流式尾行/排水仍走原 `renderedBlocks` 路径）。⑤ 过渡态与遗留见 §8.12。
- **build 142 原生时间线渲染注记（不升规范版本；v1.14 视觉/交互规范不变）**：时间线内部容器与行渲染由 build 140–141 的 flipped `UITableView` + `UIHostingConfiguration`/`automaticDimension` 行改为原生 UIKit/TextKit 行（`HMNativeMarkdownLayout` TextKit 1 布局、`HMNativeRowModel` 固定高度计算、`HMNativeSectionViewFactory` 原生 section 复用、`HMNativeRowCell` 固定高度 cell、`HMNativeTimelineTableController` 只读几何高度账本与默认 `.inPlace` 高度更新），保留翻转 `HMNativeFlippedTableView`、流式「全文预留高度、只显形」与 footer/复制高度预留（落定仅显形不改行高），回底按钮仍在底栏顶上方 12pt（`.padding(.bottom, bottomColumnGap + 12)`）。所有 v1.14 槽位、气泡/Markdown/过程组/历史栏/运行态/尾部视觉令牌与交互入口沿用冻结规范，无新页面槽位/设计令牌。旧 141 UIKit 行视图路径完整保留作回退，旧 `timeline_stability_replay.py` 检查继续生效；原生路径由 `native_timeline_replay.py` + `HMNativeRowLayoutTests`（14 例）/`HMNativeTimelineGeometryTests`（13 例）覆盖，真机手感与 `.inPlace` 行为待最终一次验收包验收。
- 依据（详细清单/证据见此三份，均为未提交审计文档）：
  - [聊天/会话页审计](ui-audit-chat.md)：51 条 = A 26 / B 3 / C 9 / D 13，P0 7
  - [根页/抽屉审计](ui-audit-root.md)：40 条 = A 26 / B 3 / C 3 / D 8（另有远程专属 R 类 3 条在第 2 节）
  - [能力与端点矩阵](ui-audit-capabilities.md)：64 功能点 = A 32 / B 1 / C 3 / D 22 / E 3 / R 3
- 分类：**A** 两端都有但 UI/行为/文案/位置不一致（必须统一）；**B** 本机独有合理保留（或远程独有合理保留，按原文口径）；**C** 远程缺（必须隐藏/诚实占位/进 backend backlog）；**D** 远程后端已有、App 远程调用层/UI 未接（功能 backlog，不是“做不到”）。

> 口径说明：能力矩阵是“能不能做”的最终依据；聊天/根页审计中的部分 C 项（远程搜索、远程排队/插话、远程斜杠命令、远程 presets/goal/todo、远程新建会话入口）在能力矩阵中实为 **D（插件已有端点、App 未接）**，本总表按能力矩阵归类执行。唯一真正的远程功能缺口是**删除/回收站/彻底删除**（插件无端点）。

## 1. 一句话结论

本机/远程共用 `ChatView`（composer、过程区、审批、模型面板、统计条、媒体页等）已经做得不错；不统一集中在 **四类“壳层”**：

1. **顶部栏 / 菜单 / 提示通道各写一套**：本机与远程的 header 右侧控件、菜单项、状态副行、通知位置/时长不同（A-02~A-08、A-18/19/24 等）。
2. **空态与新建会话语义不同**：本机是欢迎创作页；远程是「此会话暂无可见历史消息」；远程聊天页无新建入口（根工作区 `+` 已有 `session/new`）。
3. **过程区/历史/权限/模型的入口与门控细节不同**：历史翻页方式、权限入口与显示名、模型切换禁用原因、本机提问卡缺失等。
4. **根页（抽屉）的数据接线缺口与历史死代码**：远程当前会话不高亮（`isCurrent:false` 硬编码）、本机工作区 `+` 新建失败静默/错开旧会话、旧 `HMDrawerOverlay` 与旧 `RemoteConnectionsView` 等仍在仓库里但 0 实例化。

**远程“缺功能”其实多数不是后端缺口**：64 项里后端就绪、App 未接的 D 类有 **22 项**；真正缺插件端点的只有**删除/移入回收站、回收站列表/恢复、彻底删除**（C 3 项）。因此顺序应是：**先 UI 统一/冻结 → 再接 D 类已有后端的功能 → 最后补 C 类后端缺口**。

## 2. 差异速览（Top 项）

### 2.1 聊天/会话页（详见 ui-audit-chat.md）
- **P0**
  - A-04 右上控件：本机是工作台按钮（或空白占位），远程是 `ellipsis` 更多菜单 → 统一为「更多」菜单，工作台进菜单按 `canOpenWorkbench` 门控。
  - A-05 菜单项完全不同：本机＝选择模型/Agent 权限/轮次导航；远程＝轮次导航/刷新到最新/复制远程诊断 → 统一一个 `HMChatMenuCard`：公共项同位置，远程维护项按能力位显示。
  - A-09 空态不同（本地欢迎页 vs 远程状态卡）+ 远程聊天页无新建入口 → 统一空态容器/版式，远程新建会话待把已有 `session/new` 接到聊天页草稿（D 类）。
  - A-19 权限入口/显示名不同：本机 header 权限面板+真实档位，远程仅 SessionInfoSheet+「可输入/只读」→ 统一入口与显示口径（远程后端 `/permission` 档位支持有限，先统一入口/文案，不造假档位）。
  - C-06 本机提问卡缺失（远程有共享 `QuestionSheet`；本机 `pendingQuestion` 恒 nil、`ask_user_question` 只画过程）→ 本机 DSH 补齐提问事件后直接复用共享 UI。
  - C-07 远程删除/回收站缺失 → 隐藏，后端补插件端点后再开。
- **P1 代表**：A-02 标题 chevron 两端不一；A-03 状态副行；A-10/11/12 composer 占位与附件文案矩阵；A-13/A-22 模型面板入口/禁用原因；A-14 历史翻页（本机自动预取 vs 远程显式单页 50）；A-15 行渲染/实时块组装；A-18 模型菜单入口缺失；A-20 危险权限二次确认位置；A-23 pin/fork 门控文案；A-24 结果提示位置；C-01/C-02/C-03/C-05/C-08 等（能力矩阵归 D/R，按能力位暂时隐藏或后续接）。
- **D 已共享**：composer 主体、过程块/运行态/设置、每轮收口 footer/复制、审批 Sheet、ModelPanelView+团队、SessionInfoSheet 骨架、错误 banner、统计条、媒体预览、协议/能力抽象。

### 2.2 根页/抽屉（详见 ui-audit-root.md）
- **P0**
  - R08 远程当前会话无高亮：`HMRootRemoteWorkspaceList` 硬编码 `isCurrent:false` → 由 ContentView 传 `activeRemoteRow?.id`（配合 profile 比对）。
  - R17 本机工作区 `+` 忽略 `startNewSession` 的 Bool 返回、无 in-flight 转圈、失败可能用旧 `currentSessionID` 打开错误会话 → 仅 `ok==true` 才打开，加进度与真实错误提示（对称远程 `+`）。
  - R23 旧 `HMDrawerOverlay` 死代码 0 实例化（旧 header/分组/footer）→ 删除或移 `Legacy/`，禁止继续修改。
  - R24 旧 `RemoteConnectionsView`/`RemoteConnectionDetailView`/`RemoteSessionRowView` 死代码且自建 `ConnectionRegistry()` 实例、旧行尾绿色小圆点 → 删除/隔离。
- **P1 代表**：R01 远程来源仍显示本机无模型引导卡；R02 本机/远程数据源行状态+重试入口不一；R03 搜索提交仅本机发 RPC、远程只过滤已加载（能力矩阵：插件已有 `session/search`，属 D）；R05/R16 未分组命名「其他会话/默认工作区」vs「未分组」、空壳组显示规则；R09 删除中/写 pending 行尾进度未统一；R11 attention 判定本机仅当前会话；R12 本机菜单缺「刷新」；R13/R18 远程权限不足静默隐藏/变淡无原因；R14 本机归档行 VoiceOver 缺「标签」；R15 添加目录本机诚实占位 vs 远程真实；R19/R20/R21/R22 新建工作区流程/空态/提示条/横幅不统一。
- **D 已共享**：抽屉容器/手势/安全区、标题+玻璃搜索圆、数据源行结构、归档三态筛选、`HMDrawerRowView`（含 build 107 行首运行环）、本地元数据标签/任务提醒、底部两枚玻璃胶囊、仅归档空态。

### 2.3 能力矩阵要点（详见 ui-audit-capabilities.md）
- 核对插件版本：`dsh-mobile-plugin@0.5.233`（实际安装路径 `...\.dsh\profiles\desktop\node_modules\dsh-mobile-plugin`）。
- **C 仅 3 项**（同一功能域，缺插件端点）：会话移入回收站、回收站列表/恢复、彻底删除/ purge。
- **D 22 项（后端已有、App UI 未接）**：继续失败回合、远程搜索、排队/插话、子代理目录/续话/打断、Goal、Todo、导出会话、已读/未读、APNs、@引用补全、斜杠命令菜单、语音输入/朗读、供应商配置、官方 DeepSeek Key、默认权限预设、Agent preset、web-search-free、远程文件工作台、扩展/插件管理、技能库、定时任务、Git 管理。
- **E 3 项（两端都无）**：最近目录、终端、侧边提问。
- **R 3 项（远程独有且已接）**：提问卡、添加目录、目录浏览/新建文件夹。
- **B 1 项**：本机默认工作区。
- 注意：`AgentCapabilities` 当前实际只分 `.localDSH` / `.aiHubWritable` / `.aiHubReadOnly` 三档；D 项要接时必须新增独立能力位或以 host 投影动态开启（`canManageTeam` 是先例），不得直接按 `isRemote` 写 UI。

## 3. 统一布局冻结稿 v1（推荐执行）

原则：**一套壳、一套组件、一套文案矩阵**；`ChatDetailView`/`RemoteChatView` 只保留导航壳 + store 构造 + 生命周期/注入；可见差异只能通过 `AgentCapabilities` / 权限位 / 连接态表达。任何新 UI 先查本规范，不允许随手分叉。

### 3.1 聊天页从上到下

1. **Header（统一三列）**
   - 左：玻璃菜单按钮（`line.3.horizontal`）→ 打开抽屉；嵌套无抽屉时统一 `dismiss()` 回退。
   - 中：统一标题胶囊（双端都带 chevron，点按开同一个 `HMSessionInfoSheet`）；双行结构见 **3.1.1**：第一行标题（可带模式/团队小图标），第二行空闲＝**工作区/项目名**（对齐 OpenCode `title + project`），运行/等待/连接异常时按优先级临时替换为状态；缺省统一「未命名会话」。
   - 右：统一 `ellipsis`「更多」菜单（替代本机工作台按钮/空白占位、远程更多按钮）。**只放会话动作，不放模型/权限/模式开关**；分组见 **3.1.3**（整理 / 会话内容与导航 / 生命周期 / 来源专属工具与诊断）。
2. **顶部瞬时通知（单一通道）**：`infoNotice`、`composerPlaceholderNotice`、SessionInfoSheet 动作结果统一为同一 `HMNotice` 位置/样式；成功 4s 自动清、error 常驻、warning 按需；不叠多套提示。
3. **内容区**：
   - 新建会话/草稿页统一见 **3.1.4**：本机与远程共用同一张欢迎页（Harness/今天想做点什么? + 模式/预设胶囊 + 工作区胶囊 + Agent|聊天分段/预设列表 + 建议任务 + composer），**模式切换就在这张页上**；只读/离线/零工作区/旧宿主用能力位禁用控件并诚实说明；不再保留 `localWelcomeState`（本机欢迎页）与 `remoteEmptyState`（远程状态卡）两套空态。已存在但内容为空的远程会话仍可按 3.1.4 进入同一欢迎页草稿状态。
   - 时间线/过程区：共享 `ChatView+Timeline`、`ActivityBlock`、`OfficialRunningStatusView`（尾部独立行）、`ConversationRowView`/`MessageBubble`；每轮收口 footer/复制/用量/时间只在最终助手回复；历史翻页目标统一为显式单页（远程现行 50 条；本机若可对齐则通过 `usesExplicitOlderHistoryLoading` 能力位开启；未对齐前差异只能由该能力位门控并保持相同视觉提示框架）。
   - 过程步骤的分页/详情控件按「数据是否分页」门控，不放假加载控件；目标/待办条按数据门控，远程接入后自动显示。
4. **底部辅助条**：`errorBanner`、busy 队列/插话条、Goal/Todo 条继续共享，由能力位/数据门控。
5. **Composer（共享 `ChatView.composer`）**：统一玻璃容器/形态/`+`/模型胶囊/mic/发送停止；占位文案按能力位矩阵（本机文件上传 / 远程文件上传 / 仅图片 / 只读）统一模板；`canSend` 决定只读诚实底栏；语音/截图/图片 tray 保持共享诚实占位直到语音接入。
6. **SessionStatsBar**：composer 下方；按 `activityDisplayBackend` 取同一设置；键盘可见隐藏。
7. **Sheets/Panels（共享，能力位门控）**：`SessionInfoSheet`（**信息与偏好**：当前模型/权限/模式只读展示、工作区路径、上下文/用量、时间、媒体、标签、通知偏好）、`ModelPanelView`（+ `canManageTeam` 团队行）、权限 Picker、`ApprovalSheet`、`QuestionSheet`、`TurnNavigationSheet`、`ComposerAttachmentSheet`、`WorkbenchView`（本机 `canOpenWorkbench`）、权限二次确认（统一触发入口）。
   - **动作收口**：置顶/分叉/归档/移入回收站/彻底删除等会话动作**只在「更多」菜单里有一份实现**；SessionInfoSheet 不再放第二套动作 tiles（如保留快捷入口，只能调用与更多菜单完全相同的 action 组件，不另写逻辑）。删除/回收站当前仅本机可用，远程 `canTrash` 待插件端点补齐前隐藏；动作结果统一走顶部 `HMNotice`。

### 3.1.1 中间胶囊定稿（v1.1，OpenCode 同构）

参考 `_ref/opencode-mobile/ios/OpenCode/Session/SessionView+Header.swift:189-306`：OpenCode 胶囊＝`会话标题`（第一行）+ `项目名`（第二行）；同步/自动重命名时标题呼吸、失败时副行显示「Couldn't rename」；点胶囊→会话详情（不是动作菜单）。

- **第一行**：`[模式/团队小图标，可选] 会话标题 [chevron.down]`；双端统一显示 chevron（表示可点开信息）；自动重命名/同步中标题做呼吸过渡（不改变胶囊宽度/位置）。
- **第二行（按优先级动态取一条）**：
  1. 等待交互：`等待你的批准 / 等待你的回答`（amber 点）
  2. 运行态：`正在生成 / 深度求索中 / 正在调用工具 N / 重试中 / 停止中`
  3. 连接/权限受限：`重连中… / 已离线 / 只读历史`
  4. 同步过渡：`正在命名… / 重命名失败`
  5. 空闲默认：**工作区/项目名**（本机如「默认工作区」「harness-mobile」；远程用 workspace/group title；取不到回退「远程会话」）。OpenCode 的 `title + project` 默认态。
- **第二行不放**：模型名、权限档名、模式名（这些是 composer 控制，不是身份/上下文）；运行中也不显示秒表（用时在时间线尾部「深度求索中，用时 x 秒」）。
- **右侧 trailing（可选 v1.1 增强，先不默认上）**：上下文压力小环（约 14pt，长会话/高压力时出现，留给标题宽度受限时自动隐藏）或只读小盾牌（仅受限时）；正常态不显示。**先落 v1.1 基本两行，压力环作为 v1.2 候选，量过最窄机型标题宽度再启用。**
- **点击**：整颗胶囊→`SessionInfoSheet`（信息与偏好），与右上「更多」里的「会话信息」菜单项是**同一个 Sheet/同一个实现**；这种“胶囊直达 + 菜单里也有一个入口”是 OpenCode 原生的有意冗余（`sessionMenuItems` 里就有 `Session Info`），不算两套逻辑。
- **不做**：胶囊内部不再套小按钮（模型/权限/停止等）；不摆多个徽标。

### 3.1.2 Composer 控制行定稿（v1.1，生成控制归这里）

参考 `_ref/opencode-mobile/ios/OpenCode/Session/SessionView+ComposerControls.swift:9-50`：OpenCode 的 composer 左侧是 `+` → `AgentChip`（模式/Agent）→ `ModelChip`（模型/推理档）→ 右侧 mic/send；权限请求走请求 dock（不是 header 菜单）。

- **`+` 附件**（共享，能力位控制图片/文件）
- **Agent/模式 chip**：本机 `selectedPreset`/`agentPresets` 已有；远程当前 `agentPresets=[]`（D 类，插件已有 `agent-presets` + `session/new(agentPreset)`）——未接入前该 chip 仅本机显示，远程不放假按钮；接入后双端同位置。
- **模型 chip（+ 推理档）**：两端已可用（composer 现有模型胶囊）——**模型切换的唯一控制入口**；header 菜单/更多菜单不再有「选择模型」。`ModelPanelView` 仍共享（从 chip 打开）。
- **权限 chip / 受限标识**：DSH 特有（本机真实权限档；远程目前 `可输入/只读`，后端补齐后真实档位）。作为 composer 控制行的一个 chip（紧凑盾牌/档位名），点开统一 `PermissionPickerView`/二次确认；只读远程显示只读底栏，不显示可写控件。远程 `/permission` 仅支持有限档位时，只展示真实可用值，不造假；`SessionInfoSheet` 只读展示当前权限。
- **团队开关**：保留在 `ModelPanelView` 内（`canManageTeam` 动态门控），或 Agent/Permission 面板内的一行；不单独塞胶囊/更多。
- **右侧**：mic（诚实占位）/ 发送/停止（`canSend`/`canStop` 门控）不变。
- **生成中设置（v1.8，对齐官方 Web）**：模型 chip / 权限 chip 在 `isSending` 时仍可点（仅 `!isReady` / `!composerActive` 门控保留）；`ModelPanelView` 的模型行/模型列表/推理档位滑条生成中可用；切换对后续发送/下一轮生效（由宿主决定是否即时采用），宿主拒绝则显示真实错误；agent 预设（仅空白会话可换）与团队协作开关生成中保持禁用。
- **空间约束**：单排 44pt 折叠态下 composer 宽度有限；`+ / Agent / 模型 / 权限 / mic / send` 放不下时，权限可收成图标或只在非默认档显示；按能力位隐藏不可用 chip（远程暂无 Agent/权限真实档位时只显示模型 chip）。不允许为了塞控件把胶囊/header 再复制一套。

### 3.1.3 右上「更多」菜单定稿（v1.1，只放会话动作）

对齐 OpenCode `SessionView+Header.swift:344-432` 的 `sessionMenuItems`（Pin/Rename/Copy Session ID/Unread/Mute/Open at Launch/Compact/Fork/Export/Media/Session Info/Archive/Delete）+ 我们的能力位：

| 分组 | 菜单项（按能力/数据出现） | 本机 | 远程 |
|---|---|---|---|
| 整理 | 置顶/取消置顶、重命名、复制会话 ID | ✅ | ✅（`files.write`/`input` 等门控；缺权限保留禁用+原因） |
| 会话内容 | 会话信息（打开胶囊同一个 Sheet）、会话媒体页、轮次导航、Compact/压缩（接入后）、分叉、导出（接入后） | 信息/媒体/轮次/分叉 ✅；Compact、导出待接 | 信息/媒体/轮次/分叉 ✅（dispatch 门控）；Compact 需确认命令入口后接；导出 D 类未接前不显示 |
| 生命周期 | 归档会话、移入回收站、彻底删除 | ✅ | 归档 ✅；回收站/彻底删除为 C 类插件缺端点，**隐藏**不放假按钮 |
| 来源专属工具 | 本机：工作台（`canOpenWorkbench`）；远程：刷新到最新、复制远程诊断 | 工作台 | 刷新/诊断 |

**呈现（v1.3）**：右按钮为 44pt 玻璃圆形 `ellipsis`，label 直接挂 **原生 `Menu`**（`.menuStyle(.button)` + `.buttonStyle(.plain)` + 整块圆角 contentShape，对齐 OpenCode `sessionMenuButton`）；菜单内容用 `Section` 分组 + 短 `Label(icon, title)`，不写长 hint、不画自绘卡片、不维护自定义卡片弹出/锚点状态。本机/远程都从同一个 `HMChatHeader` 的 Menu 入口出（由外层注入可用 actions），不再调用 `onOpenMoreMenu` 弹卡片。

**明确移除**：选择模型、Agent 权限、模式/Agent preset、团队开关、上下文环等**不是会话动作**的项，全部从「更多」移出（模型/权限/Agent→composer 3.1.2；上下文→胶囊 v1.2 候选或统计条）。「轮次导航」保留在更多菜单的会话内容组（DSH 特有导航，没有更合适槽位；不进 composer/胶囊）。

### 3.1.4 新建会话页定稿（v1.2，双端共用欢迎页 + 模式/工作区切换）

用户确认（2026-12-30，截图基线：本机新会话页 `新会话` 胶囊 + `Harness / 今天想做点什么？` + `标准模式`/`workspace` 胶囊 + `Agent | 聊天` 分段 + 建议任务 + 底部 composer）：**新建会话时远程与本机都用这张欢迎页**；模式切换是这张页的核心内容，设置里没有模式选择、也不再新增一处，避免同一能力多个入口不一致。

- **组件**：抽取单一共享 `NewSessionWelcome`（把 `ChatView+EmptyState.localWelcomeState` 泛化为共享实现），本机 `ChatDetailView` 草稿与远程新会话草稿都用它；不再保留「本机欢迎页 vs 远程 remoteEmptyState」两套空态。
- **版式（双端一致，从上到下）**：
  1. Header 胶囊按 **3.1.1**：第一行「新会话」+ chevron；第二行空闲显示**工作区/项目名**（草稿未选时显示「选择工作区」/缺省）；运行/等待/连接受限仍按优先级临时替换。**草稿胶囊第二行不再显示「标准模式 · 模型名」**（模式/模型由内容区胶囊与 composer chip 承载）。
  2. 中央欢迎区：`Harness` 大标题 + `今天想做点什么？` + **模式/预设胶囊**（本机取 `agentPresets`/`selectedPreset`；远程取 `/agent-presets` 目录）+ **工作区胶囊**（本机 workspaces；远程 `workspaces` 分组，草稿需选定一个远程工作区）+ **`Agent | 聊天` 分段**（仅当该 host 实际返回对应预设时显示；否则显示 host 实际提供的预设列表/选择器，不硬编码名称）+ 建议任务 chips（统一文案，点按填入草稿，不自动发送）。
  3. Composer：共享 `ChatView.composer` 的 `+`（图片/文件）、占位、mic、发送/停止；新建会话未落地时**首次发送**落地会话。
- **数据/能力门控（差异只走能力位/真实数据，不按 isRemote 改版式）**：
  - 本机：`agentPresets`/`selectedPreset`、workspaces、`startNewSession(in:)`（Bool 语义）现有。
  - 远程（D 类，后端已有、App 未接，本批接线）：`GET agent-presets`（列表/read）；`session/new` 传 `workspaceId + agentPreset`（插件 `session-new.js:148-151` 已有该参数；App `AIHubDirectClient.newSession` 目前只传 `workspaceId`，需扩展）；`RemoteConversationStore.agentPresets/selectedPreset/switchPreset` 不能继续 `[]`/no-op，需从目录填充并驱动欢迎页模式胶囊/分段；远程工作区来自 `state.workspaceGroups/items`。`session/new` 需 `dispatch` 权限；`readonly` / 无 dispatch / 离线 → 同版式但模式胶囊/工作区胶囊/composer 禁用并给真实原因（如「当前电脑为只读，无法新建会话」），不造假；`readonly` 仍显示只读底栏的诚实状态。
  - 远程零工作区：仍显示同一欢迎页；工作区胶囊显示「电脑端暂无工作区」并可打开 `RemoteAddWorkspaceSheet`（或在电脑端创建）；发送禁用并说明；不自动造假工作区。
  - 远程旧宿主/无预设目录：不硬编码「Agent/聊天」分段；只显示 host 实际返回的预设，缺失时隐藏预设胶囊并显示真实原因。
- **生命周期**：
  - 本机：沿用现有草稿链路（无 session→draft；有模型时自动准备空白会话；切换预设/工作区走 `startNewSession(in:)`，仅成功才提交/打开；草稿写 last-chat 规则不变）。
  - 远程：**草稿阶段不反复在 PC 上铸空白会话**（规避 R32）；工作区/预设只改草稿选择；**首次发送时**调用 `session/new(workspaceId, agentPreset)` 取得 sessionId → 立即发首条消息 → 打开 `RemoteChatView`（复用 `AIHubDirectClient` 同一 client 实现）。**远程根页工作区 `+` 改为打开同一远程草稿欢迎页并预选该工作区**（不再立即建空白会话）；本机工作区 `+` 维持 `startNewSession`（空白会话 + 欢迎页）。发送失败保留文字/图片/文件草稿并显示真实错误可重试。
- **验收**：无记录首屏（本机/远程来源）都是这张共享欢迎页；两端都能在 host 支持的范围内切换预设与工作区；胶囊/内容/composer 视觉一致；远程新建后进入同一 `RemoteChatView`、本机进入 `ChatDetailView`，模式/模型正确落地并保持；只读/离线/零工作区/旧宿主的禁用与原因诚实可见。

### 3.1.5 助手回合尾部与子面板（v1.8，官方 DSH Web 口径）

- **助手回合尾部单行**（本机 `MessageBubble.officialFooterRow`）：顺序 **复制图标**（`doc.on.doc`/`checkmark`，16pt glyph，静止 tertiary/已复制 success）→（本机无 message 级分叉/反馈，跳过）→ **数据库用量 pill**（`cylinder.split.1x2` 15pt + 宽屏「用量 X tok」12 medium tabular-nums；窄屏 ≤480 仅图标）→ **时间**（12 medium monospacedDigit；今天 `HH:mm`、同年非今天 `M月d日 HH:mm`、跨年 `yyyy年M月d日 HH:mm`）。视觉行高 28（`HStack spacing 12` + `.padding(.vertical, 6)`）、首 glyph 与正文左缘对齐、无底板/玻璃圆；每个图标按钮 44pt 命中区用负 padding 实现、不撑布局；时间不可点（`allowsHitTesting(false)`）。用量只在 `totalTokens > 0 && effectiveUsageDetail == .detailed` 显示；只有回合结束（`isTurnTail && footer != nil`）出现；无 footer 时回退 `copyOnlyRow`。用量详情 `.sheet(item:)` 以快照 `TurnUsageDetailSnapshot(totalTokens, time)` 挂在稳定 `assistantMessage` 层（footer 被清也不撤 presenter），内容只展示真实「本轮用量 / 精确 totalTokens tok / 时间」，不伪造 model/cache/input/output 明细。
- **生成中可改模型/权限**：见 §3.1.2 生成中设置；`modelChip`/`permissionChip`、`ModelPanelView` 模型行/列表/推理档位、本机与远程 `selectModel`/`setRemotePermission` 均不再因 `isSending` 禁用；agent/team 保持禁用。
- **模型/权限子面板**：`SessionInfoSheet` 内点模型或权限行 → 子 sheet（`PermissionPickerSheet` / `modelPanel`）**立即弹出**；点空白/下滑关闭 → 回到 `SessionInfoSheet`；再关才回聊天。`modelPanel == nil`（未传）才走旧的「先 dismiss 信息页 → 0.35s 后由父层弹模型」兜底；两处生产调用点（`ChatDetailView` / `RemoteChatView`）均已传。
- **助手回合尾部（v1.10，本机/远程统一）**：本机与远程（纯文本最终助手行走 `MessageBubble`；富行尾行走 `ConversationRows` 富行尾行）共用 `AssistantTurnFooter.swift` 的 `HMAssistantTurnFooter` 同一单行；数据来自 `ChatMessage.footer`（真实 totalTokens/time）与 `copyMessageText(message)`（复制完整正文）；旧 `ConversationMetadataFooterView` metaLine 仅保留给非尾且仍带 metadata 的行。

### 3.2 根页/抽屉从上到下

- 壳：`HMHalfDrawerContainer` 不变；宽度/安全区/键盘隔离不变。
1. 顶部标题行：`Harness Mobile` + 玻璃搜索圆 → 展开胶囊；共用 `HMRootHeaderView`。
2. 数据源行区：本机「运行中/启动中/异常」+ 异常/未就绪时的行内「重试」；每个远程档案「在线 xx ms / 连接中 / 离线 / 需重新配对」+ 行内重试/修复 + 线路 ›；统一 44pt、圆角 10、选中 `surfaceMuted` + `.isSelected` trait；远程延迟/线路/档案管理作为远程专属 trailing 保留。
3. 工作区标题行。
4. 无模型引导卡：**仅 `source == .local` 显示**（远程来源不显示本机模型提示）。
5. 滚动列表：
   - 顶部单一反馈槽：warning > error > success，成功 4s，统一 `HMNotice` 样式/关闭按钮/语音播报。
   - 「已置顶」组；工作区组统一改用 `HMSidebarWorkspaceHeader`（folder 图标/折叠/计数/右侧 `+`）；默认态两端都显示 0 会话真实工作区，搜索/仅归档隐藏空壳；未分组统一命名「未分组」、tray 图标、无 `+`/无工作区菜单。
   - 会话行只用 `HMDrawerRowView`：行首 14pt 槽 18pt 运行环（build 107 口径）；标题当前会话 semibold+浅灰底（**远程必须接 `activeRemoteRow?.id` 高亮**）；行尾 18pt 槽 attention/unread 7pt 圆点 + 删除/写 pending 进度（统一 accessory）。
   - 菜单/VoiceOver 动作两侧统一集合，按能力/权限门控：能禁用则保留并给原因（如缺 `files.write/input/dispatch`、离线），不静默消失；本机补「刷新会话」与归档行「标签」；归档行点击统一 warning 文案「已归档，取消归档后可查看」。
   - 工作区 `+`：本机按 `let ok = await chat.startNewSession(in:)` 仅在 `ok` 时打开新会话，加 in-flight 转圈与错误提示；远程保持 `isWritePending` 转圈/成功才打开/真实错误；无权限/离线统一禁用态+原因；远程空白会话复用缺口（C→后端幂等）暂由 `+` 防重复转圈缓解。
   - 空态统一组件（图标+主文案+按状态主按钮：重试/重新配对/新建会话）；文案模板统一。
6. 底部固定两枚玻璃胶囊（48pt，bottomBarReservedHeight 64）：左=新建工作区（按 source 分流 Sheet）+ 视图选项（三态归档筛选）；右=配对电脑/扩展/设置；搜索聚焦淡出。

### 3.3 本机独有 / 远程独有（保留但不得污染对方）
- 本机独有：默认工作区、工作台、本机多目录不支持（诚实占位 alert）、供应商配置/本机回收站/本机设置页；仅按能力位/本机来源显示。
- 远程独有（合理）：线路/延迟/重连/重新配对/删除电脑档案、目录浏览/添加目录、提问卡（待本机补齐后共享）、`files.write/input/dispatch/approve` 权限模型；统一放在同一数据源行/同一菜单/同一 Sheet 框架内。
- 不统一（后端缺口）：远程删除/回收站/purge → 继续隐藏，进插件 backlog；不造假按钮。

### 3.4 UI 冻结规则（自本规范起生效）
1. **冻结范围**：聊天页/根页的结构、控件位置顺序、文案模板、样式与交互行为以本规范为准；不再允许为单个来源（本机或某台电脑）随手新增一套 header/menu/row/notice/sheet。
2. **允许改动**：① 按审计清单修 A 类（先 P0/P1，P2 收敛）；② 新增功能必须按本文 3.1/3.2 的既有槽位接入，并新增/复用显式能力位（`AgentCapabilities` 或 host 投影动态能力），同位置同行为同文案；③ 后端做不到 → 隐藏或诚实占位（写明原因），不画假按钮/假数据。
3. **新功能加入流程**：先补能力位/契约 → 再按冻结布局接入 → 同步更新本文件对应槽位（“冻结稿 v1.x”）→ 独立审查确认未分叉。
4. **禁止**：按 `isRemote`/来源名直接分叉 UI；在远程分支硬编码禁用状态；修改已冻结布局未更新规范；保留/改动 0 实例化旧抽屉/旧远程连接页。
5. **待清理死代码**：`SessionDrawer/HMDrawerOverlay.swift`、`HMDrawerModel` 旧壳相关、`HMDrawerLocalActionCoordinator`、`RemoteConnectionsView.swift`、`RemoteConnectionDetailView.swift`、`RemoteSessionRowView.swift`、`SidebarComponents` 旧组件（`HMSidebarSearchField`/`HMSidebarFilterChip`/`HMSidebarSessionRowContent`）——执行前 lead 复核 0 引用（当前审计为 0 实例化）。

## 4. 建议执行批次

- **批次 1（先修根页 P0，独立小改，风险低）**：R08 远程当前会话高亮；R17 本机 `+` 新建失败/进度；R23/R24 死代码移除（确认 0 引用后）。
- **批次 2（聊天页 header/notice/空态统一，按 v1.1）**：A-04/A-05（右上统一 `ellipsis` 更多菜单＝会话动作；本机工作台/远程刷新/诊断按来源进对应分组；模型/权限从菜单移出）；A-02/A-03（标题胶囊＋状态副行按 3.1.1：空闲项目名、运行/等待/连接状态优先；A-08/A-13/A-24 统一 HMNotice）；A-18/A-19（模型/权限控制迁到 composer 控制行 3.1.2，`ModelPanelView`/`PermissionPickerView` 共享，不再在 header 菜单重复）；A-09 空态模板统一（不先做远程聊天页新建假按钮）。→ 同步跑 `check.py`/三套 replay/独立审查。
- **批次 2.5（新建会话页统一 + 远程新建/预设接线，按 3.1.4，v1.2）**：抽取共享 `NewSessionWelcome`（本机/远程同版式）；远程接 `agent-presets` 目录（`agentPresets/selectedPreset/switchPreset`）与 `session/new(workspaceId, agentPreset)`、远程工作区选择；首次发送落地远程会话；只读/无 dispatch/离线/零工作区/旧宿主诚实禁用与说明；新增/复用能力位（`supportsRemoteNewSession` 或 `agentPresets` 非空 + dispatch 权限）。属 D 类（后端已有），与 UI 统一同批做完才能让远程「新建会话 + 模式切换」真正与本机一致。→ 同步跑 `check.py`/三套 replay/独立审查。
- **批次 3（悬而未决的 P1 统一）**：A-10/A-11/A-12 composer文案矩阵；A-20/A-21/A-22/A-23 权限/模型门控文案；A-14 历史翻页；R01/R02/R03（搜索提示）/R05/R09/R11/R12/R13/R14/R15/R18/R19~R22 等根页 P1。每批一个区域，不跨屏大改。
- **批次 4（P2 收口）**：A-01/A-06/A-07/A-12 等宽屏/嵌套/提示时长/占位细节；R04/R06/R07/R10/R16/R21/R22 等。
- **冻结后功能批次（D 类优先，后端已就绪）**：远程排队/插话 → Goal/Todo → 远程搜索/斜杠/@引用 → 设置面（供应商/Key/默认权限/联网搜索）→ 语音 → 导出/已读/APNs/继续回合/文件工作台/插件技能定时 Git 等，按用户价值再排（Agent preset 与远程新建会话已在批次 2.5 接入）。
- **后端 backlog（C 类）**：插件补 `/session/delete`（回收站）、`/session/purge`、`/trash`、`/trash/restore`（与现有 `workspace/archive-session` 同风格、`files.write` 权限、requestId 幂等/逐条回执）后再打开远程删除/回收站 UI。
- **本机后端缺口（C/R 类，后续）**：本机提问卡事件（DSH 下发后复用共享 `QuestionSheet`）；本机多目录工作区 API（DSH 0.3 无，保留诚实占位）。

## 5. 需要产品/用户确认的开放项（附推荐）

1. **Header 右侧统一为「更多」菜单＝会话动作**（OpenCode 口径）；模型/Agent/权限/团队移到 composer 控制行；工作台/刷新/诊断进更多菜单来源专属组——推荐按 v1.1 冻结。
2. **未分组统一命名「未分组」**（取代本机「其他会话/默认工作区」），删除工作区文案随之统一——推荐。
3. **空壳工作区**：两端默认态都显示 0 会话真实工作区，搜索/仅归档时隐藏——推荐按远程现口径统一。
4. **当前远程会话高亮**：由 `ContentView` 传 `activeRemoteRow?.id` 到根页（零后端改动）——推荐。
5. **旧死代码**（`HMDrawerOverlay`、`RemoteConnectionsView`/Detail/Row、旧 Sidebar 组件）：确认 0 引用后直接删除（或移 `Legacy/`）——推荐删除，避免误改。
6. **提示条统一**：全部迁 `HMNotice`，成功 4s、错误常驻——推荐；本机 `+` 失败提示复用同通道。
7. **历史翻页**：最终统一显式单页 50 条（远程现口径）；本机对齐前以 `usesExplicitOlderHistoryLoading` 能力位门控且保持同一视觉框架——推荐。
8. **新建会话页双端统一（用户已确认，v1.2）**：远程与本机共用同一欢迎页（含模式/预设切换、工作区胶囊、Agent|聊天分段/预设列表、建议任务、composer）；远程接插件已有 `agent-presets*` 与 `session/new(agentPreset)`，首次发送落地会话；只读/离线/零工作区/旧宿主同版式 + 诚实禁用/说明。设置里不再加模式选择（这张页 + 已存在会话的 composer Agent chip 是同一能力的两个自然位置）。

## 6. Capability-gated 预留槽位（v1.7「UI frozen」）

这些槽位在远程功能接入前就冻结视觉/位置/门控；**功能没接前整块不渲染，不放假按钮、假数据、假状态、假占位**。本机已有的 `ApprovalSheet`/`GoalBarView`/`TodoPanelView`/`pendingBusyStrip` 已按本节对齐；build 135 远程 Goal/Todo 投影也直接复用 `GoalBarView`/`TodoPanelView`（组件未改）；远程接数据/事件时只填真实数据，不再另造视觉。

### 6.1 总原则

- **只按能力/权限/连接态/真实数据门控**：`AgentCapabilities`、`capabilities.canEditGoal`、`supportsBusySend`、`canRespondApproval`、`canStop` 等；禁止按 `isRemote` 或来源名随手分叉。
- 不支持/无数据 → **整块不渲染**（不留空壳、不占位）；只读可查看的信息保留，写操作必须额外检查写能力——要么不渲染写按钮，要么保留但禁用并给出真实原因文案。
- 复用共享视觉：`HMNotice`、`HMSettingsIconTile`/`HMIconTile`/`HMSettingGlyph`、`HMBadge`、`HMButtonStyle`、`HMSettingsGroup`、`HMSheetCloseButton`、`HMSheetMetrics`；新组件须先登记进本规范。
- 新功能接入流程：能力位/契约 → 按冻结槽位接入 → 同步更新本文对应槽位 → 独立审查确认未分叉。

### 6.2 审批卡（ApprovalSheet）

- **呈现**：`.sheet(item: pendingApproval)`，非 bottomColumn 常驻；门控 `pendingApproval != nil && capabilities.canRespondApproval`；本机/远程共用同一 `ApprovalSheet`。
- **结构**：导航 inline 标题「需要你的批准」（正文不再重复大标题）；顶部 `HMSettingsIconTile(symbol: "exclamationmark.shield.fill", color: HMIconPalette.orange, size: 48, iconSize: 22, cornerRadius: 13)`；说明 14 regular secondary；详情卡 r18 `HMColor.surface`；行标签 12 medium secondary、值 15 medium textPrimary（命令 monospaced 14）；详情行分隔线 `leadingInset: 43`（14 卡内 + 18 + 11）；命令原文可展开，44 热区。
- **操作区**：`.safeAreaInset(edge: .bottom)` 固定（`.medium` 半屏也始终可见）；按钮 `HMButtonStyle(kind: .primary, height: 50)`「允许一次」与 `HMButtonStyle(kind: .destructive, height: 50)`「拒绝」；`isRespondingApproval` 期间禁用并显示进度；`onDecision`/haptic/a11y 不变。
- **状态**：错误 `HMNotice(tone: .error)`；`.presentationDetents([.medium, .large])`、`.presentationDragIndicator(.hidden)`、`.interactiveDismissDisabled(true)`（必须明确决定，不给 ×）；容器 padding `HMSheetMetrics` 16/12/24。
- **远程接线（已接）**：审批事件 → `pendingApproval`；`AIHubDirectClient.respondApproval`（`approval/respond`）与 `canRespondApproval` 已有，远程审批卡/respond 已在 build 96/97 接通（2027-01-01 复核确认）；**已知限制：同一时刻只显示一张审批卡（单槽），多卡并发后置**；Bark 后台通知/深链见 build 134。

### 6.3 Goal 条 / Todo 条（bottomColumn 第 2、3 槽）

- **bottomColumn 顺序**：`errorBanner → GoalBarView → TodoPanelView → commandNotice → slashPanel → pendingBusyStrip → composer → SessionStatsBar`；外边距 12、间距 6。
- **GoalBarView**：`goal != nil` 才渲染（无数据不占位）。外卡 r18 `HMColor.surface` 无描边；左 22 图标槽 + 间距 10 + 左右内边距 12（文字 x=44）；主标签「目标」15 medium textPrimary；phase 13 medium secondary，**统一中文**（`GoalBarView.phaseText(for:)`：active→进行中 / paused→已暂停 / blocked→已阻塞 / completed→已完成 / 其它→已结束，不显示英文 raw phase）；正文 14 medium；整行可点打开 `GoalActionSheet`（不画幽灵编辑入口）。
- **TodoPanelView**：`!todos.isEmpty` 才渲染。外卡 r18；左 22 槽（20 进度环）+ 间距 10 + 左右 12；折叠头高 48–52（现 50）；「任务」15 medium + `fixedSize` + `layoutPriority(2)`；计数/状态 13 medium secondary（去胶囊底）；展开项只读状态图标 + 14 regular，**不画可点 checkbox**；`.accessibilityElement(children: .combine)`。
- **GoalActionSheet**（CommandPalette 内）：写操作（暂停/恢复/编辑/清除/编辑卡）`if store.capabilities.canEditGoal`；只读时显示 `HMNotice(tone: .info)`「当前连接不支持修改目标，仅可查看。」且副标题「查看当前会话目标内容」，不画假按钮。编辑输入 16 regular / r10 `HMColor.field`；按钮 15 semibold / 14 medium；空态卡 r22；脚注 14 regular secondary。
- **能力位注意（build 135 更新）**：本机 `.localDSH` 与远程 `.aiHubWritable` 的 `canEditGoal` 均为 true（v1.14 起 `.aiHubWritable` 显式给真值）；`.aiHubReadOnly` false。远程 Goal/Todo 投影与 `/session/goal` 动作（pause/resume/edit/clear，无 complete）已接；`GoalActionSheet` 写操作在远程可写连接下可用，只读连接仍只显示 `HMNotice(.info)`。
- **远程接线（build 135 已接）**：远程 goal/todo 投影（`session/projection` 整帧 + `/session/stats` projections 基线 + 动作响应）直接喂这两个既有组件，不另写栏；只读时同样只展示、不显示写入口。

### 6.4 子代理

- **一级（已有）**：官方过程区 `OfficialProcessPresentation` 的 `.subagents` 类别（`subagent`/`subagent_fork` → 「正在协调子智能体/已协调/子智能体」）；过程行/审批行认出子代理工具名；沿用过程区既有折叠/行规范。
- **二级（未接前不渲染）**：子代理列表/打开子代理会话不显示任何入口或占位；**禁止**在 composer 或 bottomColumn 加常驻条。
- **将来接入（只读优先）**：A 官方过程区组头显示计数 + 可展开子代理列表；或 B `SessionInfoSheet` 只读行；列表行 22 glyph + 16.5 medium 标题 + 14 secondary 副行、行高 ≥56，状态（运行中/完成/失败）取真实字段；新增 `supportsSubagentControl` 之类能力位之前只读，不提供打断/续话假按钮；子代理会话页复用聊天页（只读或按真实能力继续），不另起皮肤。

### 6.5 排队条 / 插话

- **槽位**：bottomColumn 第 6 槽（composer 正上方）；门控 `store.capabilities.supportsBusySend && (本地 pending 非空 || store.queuedBusyItems 非空)`（`ChatView+Composer.showsPendingBusyStrip`，本机/远程同一条件）。
- **组件 `pendingBusyStrip`**（v1.12 起由 `HMBusyQueueStrip` 承载，本机/远程共用）：r18 `HMColor.surface` 无描边；外层横向 12、行内左右 12；行 minHeight 54；行首 22 槽 `HMSettingGlyph`（`hourglass`=排队 / `bolt.fill`=插话；进度用 `ProgressView`）；标题 14 medium textPrimary、摘要/预览 14 regular secondary；去掉纯装饰的尾部图标；无操作按钮时 a11y `.combine` 保留（有按钮时整行 `.contain`，按钮各自可聚焦）；文案「已排队/插话请求」真实。本地 optimistic 行（无 host itemId）只读。
- **动作槽（v1.12，仅远程 `queued` 项）**：文字列下方行内小胶囊（视觉 28 高 / 负 padding 命中 44，不撑行高）：`编辑`（accent；仅纯文本项，含图片/未知块不显示）、`提前插话`（accent；仅 `isSending` 运行中）、`撤回`（danger）。编辑在本行内展开（标题「编辑排队消息」、16 regular/r10 `HMColor.field` 预填文本、`取消`/`保存`）；在途显示 `ProgressView`/「处理中…」，其余动作禁用；编辑 A 时其余行 `编辑` 禁用（不静默覆盖未保存文本）。失败走统一错误横幅（插件宿主错误真实 400+`error.code`/403/404/5xx/408/网络原因；5xx/408 保行、不判成功）；不支持（能力位 false）或未连接（无实时流/重连提示）时整段动作槽不渲染，绝不画假按钮。
- **能力分层**：`supportsBusySend`（121 已接 `session/send mode=queue|steer`）；`supportsBusyQueueCancel`（撤回/取消，build 133 已接 `session/queue/update kind=remove`）、`supportsBusyQueueEdit`（编辑/提前插话，build 133 已接 `kind=edit` / `kind=steer`）。`.aiHubWritable` 两者 true；`.aiHubReadOnly`/本机默认 false。
- **composer 本次模式胶囊**：`canSendBusy`（`isSending && supportsBusySend && !isRunningCommand && hasDraftContent && !busySendInFlight`）时显示 `busyModeChip`（视觉 24 胶囊 + 44 热区；点按 `busyModeOverride = mode.opposite` 只影响当前草稿周期）；忙发时尾部顺序 `[busyModeChip, Stop(当 canStop), 忙发发送]`，占位 mic 暂隐；`busySendInFlight` 分支最优先（`isSending && canStop` → Stop，否则 44 进度）；不得因挂 chip 破坏 121 的 `sendOrStopButton` 分支。
- **远程接线（build 133 已接）**：`session/queue` 帧 → `queuedBusyItems`（仅 `placement=='queued'`；`steering` 只是回执不进行）；`queue/update` 的 edit/remove/steer 经 `AIHubDirectClient.queueUpdate`，错误原样抛 `AIHubDirectError`；本地 optimistic `pendingBusySends` 与队列项按 clientMessageId（`source.rpcId` 的 `mobile:` 前缀）对账，命中后由队列项取代；状态只显示真实字段（placement / 在途动作 / 真实错误），不显示猜测的 sending/failed。

### 6.6 能力位速查（截至 build 135）

| 能力/门控 | 本机 `.localDSH` | 远程 `.aiHubWritable` | 远程 `.aiHubReadOnly` | 用途 |
|---|---|---|---|---|
| `canRespondApproval` | ✅ | ✅ | false | 审批卡能否响应当前审批 |
| `canEditGoal` | ✅ | ✅（build 135） | false | Goal 条写操作/编辑门控（远程 Goal/Todo 投影与 `/session/goal` 动作已接） |
| `supportsBusySend` | ✅ | ✅ | false | composer 忙发 chip/pendingBusyStrip/忙发发送（本机忙发链路 121 已有，chip/pending 同样生效） |
| `canStop` | ✅ | 按宿主 | 按宿主 | Stop 按钮 |
| `supportsBusyQueueCancel` / `supportsBusyQueueEdit` | false（已定义，本机不显示） | ✅（build 133） | false | 队列撤回（remove）/ 编辑（edit）与提前插话（steer），`session/queue/update` |
| `supportsSubagentControl` | —（未定义前只读） | 未接 | 未接 | 子代理打断/续话（后续） |
| `canTrash` / 回收站 | ✅ | ❌（插件缺端点，隐藏） | ❌ | 回收站/彻底删除 |
| `canOpenWorkbench` | ✅ | ❌ | ❌ | 工作台 |

> 表为冻结时的真实接线口径；新增能力位必须同步本表。

## 7. 现行设计令牌速查（v1.7 生效值）

> 历史版本段（v1.4/v1.5 中旧的 16.5/13.5/16 等）只作变更记录；**以本表为现行值**。

- **彩色 tile**：`HMSettingsIconTile` 三档 **30×30 / icon 15 semibold / r8**（入口行、根页来源/模型卡、preset 选择器行）、**34×16/r9**（供应商/官方卡）、**48×22/r13**（Hero 卡：扩展、配对扫码引导、审批卡图标）；详情选项行仍单色 `HMSettingGlyph` 22 列；`HMIconTile` 22/15 用于 Goal/Todo 等左图标槽。
- **字号/字重/颜色**：
  - Hero 标题 **18 semibold**；设置 Hub 行标题 **17 regular**（选中 semibold）；供应商/根页卡 **16.5 semibold**。
  - Option / Toggle / ControlBlock **17 medium**；Info 值 **15–16.5**；Hub value **15 regular**；分组说明 14 regular secondary。
  - 输入 **16–17 regular**（SearXNG 等宽 16；多行 16；单行设置输入 17）；**不得低于 16**（避免聚焦放大）。
  - 副行/脚注/说明/信息文字 **14 regular textSecondary**（工具说明/失败原因/warning 原因同为 14）；`textTertiary` 仅装饰/chevron/占位。
  - 节头/分组头 **15 medium textSecondary**（`.isHeader`）；preset 行标题 16.5 medium、副行 14；审批/Goal 行标签 12–13 medium secondary；chevron **13 medium**（viewer 内小 chevron 可 12）。
  - 根页来源行标题 17（选中 semibold）/状态 14；工作区名 16.5 medium、计数 14；会话行 16.5（当前 semibold/有状态 medium/普通 regular/归档 tertiary）；Todo 项 14；Stats hero 20 bold、脚注 14 secondary。
- **行高**：Hub 58；Option 58；Toggle 58/68；Info 52/62；preset/选择器行 56；Todo 折叠头 50；pendingBusyStrip 行 54；sheet 顶栏关闭钮 44；热区不足 44 的一律外层 44 `contentShape`。
- **圆角**：分组卡 r22（`HMMetrics.radiusL`）；内卡/well/sheet 内卡/审批详情卡/Goal-Todo 外卡 **r18（`HMMetrics.radiusM`）**；输入/小标签 r10（`HMColor.field`）；tile r8/r9/r13；Hero 单列卡 26/20；审批卡图标 r13。
- **分隔线**：`HMSettingsDivider` `.row = 46`（详情 22 glyph 列 14+22+10）默认、`.hub = 56`（14+30+12）、`.control = 14`、`.exact`；线路页行距 10 → 文字 x=46；Stats statRow 48、legend 29；删除确认分隔线 40。
- **sheet**：导航式统一 **leading 44pt `HMSheetCloseButton`**（18 semibold xmark/accent/双层 Circle/plain/fixedSize/内置 Haptic），trailing 只放确认/保存/操作；半屏自适应面板无关闭钮（下滑关）；沉浸式 viewer 关闭钮 **右上 44 玻璃圆**；容器 `HMSheetMetrics` **16/12/24/16/maxW640**；卡片不叠第二层玻璃（原生表面 + `HMColor.surface` 内容）。
- **`HMNotice`**：圆角沿用既有；关闭钮视觉 26 圆 + **44×44 热区**（负 padding 不撑高）；error 常驻、success 4s；`HMNotice(tone: .error/.info/.success/.warning)` 替代自绘错误行/banner。
- **按钮**：主/危险操作用 `HMButtonStyle(kind: .primary/.destructive, height: 50)`（审批卡等关键操作）；顶栏/行内动作 44 热区；行内小胶囊 28 视觉 + 44 热区（如「使用中」徽标；网络线路页行内旧「手动固定/切换」按钮已于 v1.14 移除）。
- **bottomColumn**：外边距 12、间距 6；内卡 r18 surface 无描边；字号 14 medium 标题 / 14 regular 副文。
- **本机助手回合尾部（v1.8，官方口径）**：单行：复制 16pt glyph（44 命中）→ 数据库用量 pill（窄屏仅 15pt 图标；宽屏图标+「用量 X tok」12 medium tabular-nums）→ 时间 12 medium monospacedDigit；视觉行高 28（上下 6）、HStack spacing 12、首 glyph 贴正文左缘；无底板/玻璃；用量详情 sheet 只展示真实 totalTokens/time；时间不可点。
- **玻璃**：顶栏/聊天动作玻璃圆/胶囊 + 单色图标；入口/卡片用彩色 tile；不在原生菜单上再叠自绘玻璃。

## 8. 已知 P2 冻结豁免清单（不阻塞 UI frozen）

下列项已登记为已知 minor/后续清理；冻结期间不做视觉重排，修 bug 或新功能接入时顺手处理：

1. **表面统一**：`hmSolidSheet` 0.72 画布暂保留（未改原生 no-op）；`SessionMediaSheet` 自绘玻璃/顶栏/36pt tab；`HMChatHeader` 副文 11pt、chevron 9。
2. **动作入口归位**：More Menu 尚未补置顶/分叉/归档/重命名（`localSessionInfoActions`/`remoteSessionInfoActions` 闭包已有）；`SessionInfoSheet` 保留置顶/静音/分叉快捷 tile + 模型/媒体/任务提醒/Agent 权限/移入回收站真实行（3 个未接入假 tile 已移除；常规字号 tile 网格已改 3 列，无障碍字号 3/2 列）。
3. **聊天细节**：远程实时富行不逐字（原「远程 metaLine 尾部」已在 build 125 统一为共享 `HMAssistantTurnFooter`，v1.10）；排水按当前档位速率匀速（build 134 起不加速，积压大时可能较久；`hardLag` 600 仅极端兜底）；复制按钮现只在排水完成后出现（v1.10）；`MessageBubble` 时间的今天/跨日不做午夜自动刷新（需共享 day-change 时钟）；回底钮材质仍 `ultraThinMaterial`（隐藏/呼吸行为保留 120 原样，用户确认）；`HMChatMetrics.cardCornerRadius=14`（Markdown 代码块/表格/系统卡）登记例外；**打字机 P2**：锚点被替换且前序同时缩短的极端 fallback 可能落前序单元中部；连续 prose（段落+标题间无结构块）合并为 1 个揭示单元（从第一段到末段逐字，不整块）；原子块（代码/表格/分隔线）在游标轮到那帧整块 0.18s 淡入（高度跳一次，官方同款）；build 134 起全程匀速、build 135 起速率按档位（慢 12/标准 18/快 26）、单帧硬上限 1 字（掉帧时宁慢不跳）；「直接显示」档与减弱动态效果走 snap 立即全文；**助手回合尾部**：远程尾行不再显示 timing/model/lifecycle/input-output 明细（官方单行口径；要详情分列需跨端扩展数据模型；非尾 metadata 行仍旧 metaLine）；**RunningStatus**：官方内容垂直中心与我们的差 ~2pt（glyph 16 vs 官方 14、minHeight 32 内居中）、`lineSpacing(8)` 单行不等值 CSS line-height 22（minHeight 32 兜住）；完成帧 `isStreamingMessage` 仍 true 时富行 config 暂缺属既有帧序；可见性 P2：`visibleKey` 仅 count+first+last、footer 行可能早于更晚 finalReply 的极端混合快照、有界翻页隐藏 `window.first` 仅 observeGrowth 兜底；冷启动 P2：`destinationRestoreInFlight` 为 Bool 非 token、`ensureLocalDraftSession` 未查该 flag（既有）。
4. **热区/可达性**：附件 24/20、slash 24、统计 30、媒体 tab 36、加载胶囊 32 等小钮；LocalSidebarPage 工作区菜单缺 VoiceOver `.accessibilityActions`；Increase Contrast 动态色未做；浅色 warning 对比度约 2.77:1（待调）；固定 pt 字号不随 Dynamic Type 缩放（既有共享组件策略）。
5. **根页/扩展**：`ExtensionsView` 加载失败时可能仍显 0/7 + 绿点（需 store 返回成功标记，未能拿失败信号）；`HMRootRemoteWorkspaceList` 顶部多 HMNotice 未 `onClose`/a11y、空态自绘、归档文案两端不一、reduceMotion 漏、权限不足菜单项静默消失（P1 后续）；`ComposerAttachmentSheet` 的 11.5/13.5 小字与 r14+描边内卡已在 v1.14（build 135）按 sheet 规范统一关闭。
6. **WebSearch/杂项**：提供方单选圈→右 ✓ 未做；HMSegmentedPicker 高度仍 38（44 热区外层）；`AIHubPairingSheet` 地址行/字号小项；`HMSettingRowHeader` 旧小字组件仍被部分详情页使用；`HMSheetMetrics` 两套内边距命名易误用；注释过时（Theme 顶部/Preset/HMPresetDisplay 等）。
7. **死代码/重复**：`SessionDeleteConfirmSheet` 与 `TrashPurgeConfirmSheet` 约 100 行重复；`SessionMediaSheet.cardFill` 复制 `HMSheetRowFill`；`SessionManagementView embedded==false` 死分支；`HMDrawerRowView:193`/`HMDrawerContextMenu:112` `isRemoteReadOnly` 不可达；`WorkbenchView errorText` 死分支；`HMChatHeader` 相关小残；`permissionControl`、`quietErrorLine` 已删。
8. **功能后续（按 §6 槽位接入）**：远程审批事件 + 推送/锁屏；子代理列表/会话；远程设置/供应商面/搜索/删除回收站后端；插件自持/新增端点。（远程 Goal/Todo 投影与 `canEditGoal` 已在 build 135 接入，见 v1.14 ⑩；P0-C Markdown 冷解析 + B3 增量已落 build 130，旧条目移出。）
9. **已知 121 残留 P2**（详见 README 121 段）：统一冷启动镜像滞后、纯图片 pending 极端闭环、结果不明 cid 复用、steer next-step 语义基线、草稿文件删除竞态、远程能力位静态无协商、`OfficialProcessViews` `isStreaming` 语义变化、多 glyph 近似等。
10. **排队条 build 133 残留**：宿主 `updateQueue` 的 edit 仅接受 text 块 → 含图片/其他块的排队项不提供编辑（可撤回/运行中提前插话）；`session/queue` 无独立 `sending/steer_requested/failed` 字段，界面只显示真实 `placement` 与在途/错误状态；未连接时保留最后已知队列项仅隐藏动作（不画假按钮）；本机 `.localDSH` 无 `session/queue`/`queue/update`，能力位保持 false（本机 busy 条仍只读展示）。
11. **build 135 残留/边界**：远程 Goal 动作契约无 complete（不提供“标记完成”入口；完成后由投影消失/phase=complete 归零）；同一时间仅一个目标动作在途（令牌），期间其他动作不发；打字机速度仅影响流式回复的逐字显示（历史消息不逐字；「直接显示」档走 reduceMotion-effective snap，不挂 30fps 时钟），不修改电脑端 DSH 设置；上滑历史自动连续展开仍需真实手指拖动武装（松手惯性保持、停稳解除），静置不会自动铺完，手动下拉/按钮/错误重试保留；归档瞬时失败只静默重取 archived 一次（仍失败保留旧数据，仅在「已归档」筛选无可用数据时给原因+重试），权限不足不自动重试；抽屉滚动闸门只恢复自己关闭的 pan，`drawerOwnsKeyboard` 语义不变。
12. **build 136 过渡态/遗留**：legacy 时间线（`ChatTimelineWindow.swift`、`ChatView+Timeline.swift`、`ChatView+TimelineEvents.swift`、`ChatView+HistoryJump.swift` 及 `ChatTimelineWindowTests.swift` 22 例）本批保留为 `-legacyTimeline` 回退，默认路径不再使用；下一批（Wave 3）清理 legacy/窗口/gate/trigger 并改写 `timeline_window_replay.py`；`ConversationRowHost` 富行流式 `revealBox` 未注入（富行流式逐字仍按旧行为，不引入新视觉）；idle repaint 仅跳过 presenting sheet 等保守条件；UIKit 容器（`UIHostingConfiguration` 自撑开高度、键盘/底部 inset、短内容 topInset、跳转定位、首屏 6×40ms 贴底、prepend 锚定 0.45s 二次稳定）在 CI/真机验收前以 `-legacyTimeline` 作视觉对照；以上均不改变 v1.14 冻结规范，无新令牌。

13. **build 137 修复（真机反馈；不改视觉规范 v1.14）**：① 预取/前插卡顿：`isLoadingOlderHistory` 不再进入 `HMChatTimelinePlanKey` / 顶部历史栏 diff token（加载栏仍 `@ObservedObject store` 实时更新，预取开始不整表重建 plan）；前插前按估算行高预补偿 `contentOffset`（`estimatedPrependShift`）、未改动可见行全部复用测量缓存、锚定收敛跳过已对齐布局；② 输入栏下方渐进模糊恢复：`HMChatTimelineRepresentable` 与 `HMComposerBackdrop` 背景显式 `.ignoresSafeArea(.container, edges: .bottom)`（列表全高延伸到 composer 下方）；③ 添加内容页（`ComposerAttachmentSheet`）的媒体行、斜杠命令行与图片质量块由 build 135 的深色 `HMSettingsGroup` 卡片改为与 `SessionInfoSheet` 一致的 `HMSheetRowFill` 灰色行胶囊（r20；`HMSegmentedPicker` 灰底用 `usesElevatedSelection` 提亮选中态），入口/顺序/文案/功能不变。视觉规范仍 v1.14。

14. **build 138 修复（修 137 底部遮挡/滚动条回归 + 滚动卡顿第一批 + 跨 cell 高度缓存 + idle 守卫；无视觉变更，规范仍 v1.14）**：① **底部几何与滚动条**：UIKit 列表铺到 composer 下后，旧 `bottomColumnGap` 少算 34pt home indicator 安全区，导致末行被 composer 裁半行、滚动条轨道伸进 composer；改由 `ChatView` 在同一命名坐标空间 `hmChatRoot` 下用 `chatRootHeight - bottomColumnMinYInRoot` 与直接测得的 `bottomColumnHeight` 取 max 合成 `uikitBottomObstruction`（legacy `bottomColumnGap` 语义不动），供 `bottomObstruction`、回底按钮与 48ms 防抖补滚共用（补滚条件 `canRescrollUIKitForBottomObstruction` 另加 `!isTimelineScrolling`，用户拖动/惯性滚动中不补滚以免抢 offset 或触发暂挂前插 force flush）；VC 将 `contentInset` 与 indicator insets 原子更新（indicator top 固定 `baseTopInset`、不再跟随短内容 top 留白放大，bottom 随遮挡变化并夹紧保证轨道 ≥80pt），inset 变化时 offset 走纯函数 `offsetAfterBottomInsetChange`（following 贴底 / 近底 ≤25pt 补偿 / 阅读中段不动），按先 layout → 读 contentSize/offset → 写 inset → layout → moveOffset 顺序执行，回底分 `pinBottomSynchronously`（不嵌套 layout）与 `layoutAndPinBottom`（外部回底命令/动画 completion）；② **行观察收口**：`ChatTimelineRowContentView` 去掉逐 cell `@ObservedObject store`（保留 disclosure 观察与 settings 环境），历史行不再因 store 任意发布（含 `isLoadingOlderHistory` 翻转、流式 75ms）整屏重算 body；仅 `context == nil` 的非官方富行加 `nonOfficialActivity` diff token，保证「加载更早步骤/详情」正常刷新；③ **跨 cell 高度缓存**：VC 有界字典（上限 240、裁到 180）缓存 SwiftUI 实测尺寸，按 item/宽度/topGap/layoutEpoch/diffToken 校验命中并预填 `measurement`（`reusesPrefilledMeasurement` 一次性消费：`preferredLayoutAttributesFitting` 命中 return copy 前清预填标记、保留 measurement 不调 super；`configureCell` 同时清 `reusesMeasurement` 避免 apply 标志串扰），实测后经 `onMeasuredSize` 回写，reconfigure/reload、reset/session、宽度/trait/动态字号/粗体/displayScale、settings 布局 epoch、disclosure、noteReportedRowHeight、pending 高度失效与 idle repaint 均按规则失效；④ **idleRepaint 守卫**：抽 `shouldRunIdleRepaint` 修原 `policy.mode != .following || !isUserScrollingActive` 优先级 bug，用户滚动/手势未收口、程序化动画、跳转、前插暂挂（仅 `deferredPrependPending` 或未过期 `pendingPrependAnchor`）时均不 reload；守卫未过时刷新待刷条目时间戳（防 >2s 持续阻塞被 TTL 丢弃）并 `scheduleIdleRepaint(delay: 0.45)` 短重试（常规 `scheduleIdleRepaint(delay: TimeInterval = 0.6)`）。以上均为几何 bug 修复与内部性能优化：无新页面/槽位/令牌，视觉、文案、字号、间距、组件顺序与 v1.14 完全一致；测试 `HMChatTimelinePolicyTests` 49→56，新增 `timeline_stability_replay.py`（945 行，34 checks，本地 replay 12→13 套）。

15. **build 139 修复（本地未发布中间构建，未推送，已并入 build 140：回退 138 跨 cell 高度缓存与强制布局；无视觉变更，规范仍 v1.14）**：build 138 已推送（`b31d559`、CI #141 全绿），真机确认底部遮挡修复有效，但出现两次 `UICollectionViewCompositionalLayout._updateVisibleCellsNow` 递归 101 次导致的 EXC_BREAKPOINT（同 Codync #1404）与掉帧。① **回退缓存**：回退 138 跨 cell 高度缓存/epoch/预填/`onMeasuredSize` 与 disclosure 缓存失效绑定（`HMChatHostingCell` 恢复 137 `reusesMeasurement` 路径，`rowHeightCache`/`shouldReuseCachedRowHeight` 移除）；② **去回调内强制布局**（对齐 `_ref/opencode-mobile` `TranscriptHostingCell`/`TranscriptLayoutProbe` 与 Codync #1251）：`applyBottomObstructionImmediately` 不调 `layoutIfNeeded`（用已布局 contentSize/offset 经 `offsetAfterBottomInsetChange` 决策，禁动画写 inset+indicator、moveOffset、`setNeedsLayout()`），`updateUIViewController` 外部命令改 `main.async` 异步执行（先记 `lastHandledCommandSerial`），prepend 锚定稳定移出 `viewDidLayoutSubviews` 至事务后 `startPendingPrependStabilizationLoop`（50ms×≤9 Task，450ms 窗口）；③ **性能补偿与保留项**：plan 预计算 `HMChatPrecomputedRowData`（`context`/`officialExists`/`richRow`）供行视图直接消费；保留底部遮挡与 indicator 修复（`hmChatRoot` `uikitBottomObstruction`、top 固定/轨道 ≥80pt、补滚含 `!isTimelineScrolling`）、行视图去逐 cell store 订阅、非官方富行 G1（复用 `richRow?.messageActivity`）与 idleRepaint 守卫（`shouldRunIdleRepaint` + 未过期锚点 + 0.45s 重试刷新时间戳）。以上全部为内部几何/生命周期修复与性能调整，无新槽位/文案/令牌/视觉变化，v1.14 不变；`HMChatTimelinePolicyTests` 56→55（移除缓存命中测试，保留底部 4 + idle 2 共 6 个新方法）、全库 337 用例，`timeline_stability_replay.py` 更新为 979 行 / 35 checks。复核：编译/API 与交叉逻辑复核进行中。

16. **build 140 倒置时间线重做（flipped UITableView + automaticDimension + 停稳 apply + 导航几何重算；含未推送 139 的崩溃修复/回退；无视觉变更，规范仍 v1.14）**：UIKit 时间线由非倒置 UICollectionView + 自撑高 cell 改为 Element X 式 **flipped `UITableView`**（参考 `TimelineTableViewController`：只给 table 设 `scaleY:-1`、`HMChatHostingCell.contentView` 反向 transform 恢复正向渲染与命中；数据序 newest→oldest，index 0 在视觉最底；`UITableView.automaticDimension` + `estimatedRowHeight=120` 系统自撑高，彻底取消跨 cell 高度缓存、`preferredLayoutAttributesFitting` 与缓存预填；参考 Signal 滚动连续性、Codync #1404 与本地 `_ref/opencode-mobile` 受控测量原则）：① **flipped 几何/inset/offset**：`contentInset.top` = 底部遮挡（沿用 `uikitBottomObstruction`），`contentInset.bottom` = 顶部 header 留白；贴底 `bottomOffsetY = -max(0, insetTop) - 1`（比几何 `-insetTop` 再退 1pt：0→-1、100→-101，避免 UIKit 把恰等于 `-insetTop` 的贴底 offset 视为已在顶端而吞掉 `scrollViewShouldScrollToTop`，确保贴底状态栏点按仍生效），indicator insets 同向设置且轨道 ≥80pt；② **保守 apply 与崩溃止血**：`canApplySnapshot` 手指 tracking/dragging/正在 apply 绝不 apply，惯性/跳转中被动 apply 等停稳（force 不越手指）；切会话 reset+apply 与外部命令经 `DispatchQueue.main.async` 移出 SwiftUI 更新栈，`applyBottomObstructionImmediately` 仍无 `layoutIfNeeded`；③ **锚定与分页**：纯历史 append（`isPureHistoryAppend`）不捕获锚，browsing 非纯 append 按 `convert` row frame 经 `anchorRestoredOffset` 恢复阅读位置；预取跑道改为 **2.8 屏**/0.35s 节流/1.2s 空页退避/2 空页暂停，56pt 下拉仅手指 tracking 武装、松手触发手动加载（`requestManualPullLoad`）；④ **跳转/导航/无障碍**：跳转落目标轮视觉顶（header 下约 10pt `jumpOffsetY`）+ 有限重试 + 自撑高稳定校验 + 用户拖动取消（`noteJumpInterrupted` 保持 browsing 不 pin）+ 回底恢复 following + `onJumpCompleted` 清绑定；轮次导航入口/sheet 与 store `jumpToTurn` 加载逻辑不变，仅列表坐标换算重做；`HMChatFlippedTableView`（定义在 `HMChatListViewController.swift` 内）支持 VoiceOver 三指分页（`.up`→`+pageHeight` 视觉顶/`.down`→`-pageHeight` 视觉底，空页/端点仅播报当前页无副作用）与状态栏点按回顶（`scrollViewShouldScrollToTop` 返回 false，先打断跳转与 VO 滚动再滚到 `maxContentOffsetY`）；空态行 `minHeight` 撑满可用视口保持 legacy 居中（仅 inset 变化时 `applyBottomObstructionImmediately` 末尾 `scheduleLayoutFollowUp()` 异步重算）、Bridge 异步命令带 `expectedSessionKey` 跨会话丢弃；被动 apply 在程序化动画中不 flush、高度重核加 `isProgrammaticScrollAnimating` 护栏，`preserveAnchor` 仅真正尾部 append 免锚（同 ID reconfigure 恢复锚），`resetForSessionChange` 取消 VO、回底钮打断跳转、轮次跳转 chosen 归一化 binding 重跑；行高自报告仅触发定向 `reconfigureRows` 重核，并保留 idle repaint 守卫（`shouldRunIdleRepaint`）。行上下文预计算（`context`/`officialExists`/`richRow`）与行视图无逐 cell store 订阅、底部遮挡与 G1 保留。**视觉规范仍 v1.14**：无新页面/槽位/文案模板/字号/间距/令牌变更，真机交互与视觉待用户验收。测试：`HMChatTimelinePolicyTests` 重写为 47 用例、全库 17 文件 **329 用例**，本地 13 套 replay（`timeline_stability_replay.py` 更新为 1093 行 / 47 checks）。复核：无 P0；P1（状态栏贴底）/测试断言已修，最终编译/API 与逻辑复核通过（Windows 无 swiftc，CI/真机待验；本地完成，未推送、未真机验收）。

17. **build 141 P0 启动即崩热修（diffable dataSource 下禁直接 `reconfigureRows`；无视觉变更，规范仍 v1.14）**：build 140（`040d5d9`）虽已推送且 CI #142（run `53176837243`）build+test 全绿，但真机启动约 4.4s 触发 `NSAssertionHandler` → `-[UITableView reconfigureRowsAtIndexPaths:]` → `performPendingHeightRechecks` 崩溃（iPhone15,3 iOS 27.3.1 `.ips` 02:40:40）——容器使用 `UITableViewDiffableDataSource`，而行高重核与空态刷新直接调了 `tableView.reconfigureRows(at:)`。修复：① `+Anchoring.performPendingHeightRechecks` 收集 `targetItems`（不匹配项预先写 `lastHeightRecheckValue` 防同高度回调重入），走 `dataSource.snapshot()` → `snapshot.reconfigureItems(existing)` → `applySnapshotWithPositionRestore(preserveAnchor: browsing, isInitialOrPin: false, allowImmediateLayout: true)`，去掉手写 `CATransaction`/锚点/`layout`；② `+ScrollEngine.handleAsyncLayoutFollowUp` 空态刷新改 `snapshot.reconfigureItems([.emptyState])` + `applySnapshotWithPositionRestore(...)`；全仓 App 代码无直接 `reconfigureRows`/`reloadRows` 调用。仅数据源更新通道修正，行高数值、视觉槽位、文案、间距与交互完全不变，v1.14 不变。测试仍 **17 文件 / 329 用例**（PolicyTests 47），`timeline_stability_replay.py` 增加禁直接 `reconfigureRows`/`reloadRows` 与 diffable `snapshot.reconfigureItems` 接线断言（更新为 1124 行 / 48 checks）。复核：141 的 P0 修复经编译/API 与逻辑复核（Windows 无 swiftc）。状态（历史更正）：**已推送 `208588a`**；CI #143（run `53183321979`）最终结果本批未核对。

18. **build 142 原生时间线默认切换（内部渲染容器/行视图重写；v1.14 规范与视觉不变）**：`ChatView` body 分支改为 `HMNativeTimelineFeature.isEnabled`（默认 true）→ `nativeMessagesArea`，否则 `HMChatTimelineFeature.useUIKitList` → `uikitMessagesArea`（build 141 flipped UIKit，仅作 fallback），再否则 `legacyMessagesArea`（旧 SwiftUI 窗口）。精确回退：`-legacyNativeTimeline` / `-legacyUIKitTimeline` 关闭原生后默认进入 141 UIKit 列表；`-legacyTimeline` 同时令 `useUIKitList` 为 false，直接进入旧 SwiftUI 路径；UserDefaults `harness-mobile.feature.native-timeline.v1=false` 亦可关原生。原生行使用 TextKit 1 全文布局预留高度、流式揭示只裁剪显形（行高不随打字机 tick 变化），footer 与复制按钮首帧预留真实高度、落定仅改透明度；固定高度由 `HMNativeTimelineGeometry`/行模型高度账本只读返回，无 `automaticDimension`/diffable，默认 `.inPlace` 原地高度更新。UI 槽位/视觉令牌/文案模板未改，规范仍 **v1.14**。计数：App **212** Swift（最大 `HMNativeTimelineTableController.swift` 与 `MarkdownView.swift` 并列 1158，无 ≥1200），测试闭包 **30**、测试 **20 文件 / 365 用例**（含已落盘的模拟器集成测试 `HMNativeTableControllerTests` 9 例，CI 模拟器编译/运行待验），replay **14 套**（`native_timeline_replay` 92 checks）。拍板方案中 >2000pt 连续正文按段落切块在当前盘上 mapper 尚未检索到落地（当前正文仍为单 `.markdown` section），已记差异；若后续补齐切块，也必须保持段落间距/排版令牌与冻结视觉一致。风险：原生路径未真机验收，`.inPlace` 模拟器行为测试已落盘但真机高度动画表现仍待确认；滚动手感/惯性、VoiceOver 分页/焦点与键盘/inset 仍待真机验收；无跨 cell 预载窗口；「Telegram 级手感」未宣称已验证；按用户拍板不再让用户反复装中间测试版，最终交付一次验收包。 本地未推审计批进一步复用 141 键盘/前后台/草稿/onAppear 事件链、补空态切会话 containment 清理与 rootView 刷新、非官方活动组展开拉详情与思考链接宿主环境、滚动门禁去掉 tracking，并将助手多图调整为列内居中（均不改 v1.14 规范版本/令牌；该本地批未推未编译，不在 #148 IPA 内）。

## 9. 冻结声明（自 build 122 / v1.7 起）

1. **UI frozen**：全 App 视觉语言、页面结构、控件位置顺序、字号/圆角/分隔线/热区、文案模板与交互形态以本规范 **v1.14** 为准（v1.7 起冻结，v1.8–v1.14 为同冻结框架下的修订）；之后只允许 **bug 修复、一致性回归修复、按 §6 槽位接入已冻结功能的真实数据/交互**。
2. 任何视觉变更必须：先改本规范（升 v1.8+）→ 说明原因 → 独立审查；不得为某个来源顺手新造 header/menu/row/notice/sheet 或假占位。
3. 新功能流程：能力位/契约 → 按 §6/§3 既有槽位接入 → 同步更新 §6.6 能力表 → 独立审查 + 门禁（check.py / 本地 14 套 replay / Node 10/10；Swift 真编译与 XCTest 走 CI）。
4. 冻结验收基线：build 122（`docs/ui-unification-audit.md` v1.7、`docs/source-map.md`、`README.md` build 122 段）；后续每版 README 记录是否触及 UI（触及必须引用本规范条款）。
