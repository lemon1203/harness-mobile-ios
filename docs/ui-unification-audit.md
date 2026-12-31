# UI 统一总审计与冻结规范 v1.6

- 日期：2026-12-30
- 基线：build 107（`62c65bb`）
- **v1.1 修订（2026-12-30，对照 OpenCode `SessionView+Header.swift:317-432`、`SessionView+ComposerControls.swift:9-50` 后修正 v1 的槽位归属）**：v1 把「选择模型 / Agent 权限 / 轮次导航」放进右上「更多」菜单是错的——OpenCode 的「…」菜单只装**会话动作**（置顶/重命名/复制 ID/已读静音/Compact/Fork/Export/Media/Session Info/Archive/Delete），胶囊点开是**会话信息**，模型/Agent 控制在 **composer 控制行**（`+ / Agent chip / Model chip / mic / send`）。本版据此定稿：**胶囊＝身份与项目（+ 瞬时状态）**，**更多＝会话动作**，**composer＝生成控制（模式/模型/权限）**，**SessionInfoSheet＝信息与偏好**。详见 3.1.1 / 3.1.2。
- **v1.2 修订（2026-12-30，用户确认）**：新建会话（草稿）页**本机与远程共用同一张欢迎页**，模式/预设切换与工作区选择都在这张页上（设置里没有模式选择，也不再加一份）；远程接线插件已有 `agent-presets*` 与 `session/new(agentPreset)`（D 类），见 **3.1.4**。原「远程没有新建入口时先落本地草稿页」的过渡口径改为：双端同一欢迎页 + 首次发送落地远程会话 + 只读/离线/零工作区诚实禁用。
- **v1.3 修订（2026-12-30，用户反馈 + 对照 OpenCode `SessionView+Header.swift:344-432`）**：右上「更多」**用 SwiftUI 原生 `Menu`（系统弹出菜单 / Liquid Glass 外观）**——与 OpenCode 的 `Menu { sessionMenuItems } label: { Image(systemName:"ellipsis") } .menuStyle(.button)` 同构；**禁止再用自绘 `HMChatMenuCard` 小卡片/气泡卡片**（260pt 多行 hint 样式与 header 不协调，已否决）。原生 Menu 内用短 `Label` + `Section` 分组，不放说明副行；未来长菜单/子菜单（如导出格式）由系统 Menu 自带滚动/子菜单处理；危险操作（移入回收站/彻底删除）用 `role: .destructive`。胶囊点开 SessionInfoSheet 与菜单里的「会话信息」仍是同一个 Sheet（OpenCode 同款有意入口）。
- **v1.4 修订（2026-12-31，build 117/118；用户要求整个 App 统一、Kimi 审美把关）**：确立「入口彩色 tile + 大字」语言与共享组件/令牌，替代此前的灰阶 16pt 入口行：① **彩色 tile**：`HMIconPalette`（12 色 + provider FNV 稳定取色 + 未知 fallback `#6E6E73`）、`HMSettingsIconTile`（白 semibold + `color.gradient` + continuous 圆角）三档 **30/15/r8（入口行、根页无模型卡）、34/16/r9（供应商/官方卡）、48/22/r13（Hero 卡）**；详情选项行仍单色 `HMSettingGlyph` 16/22 列，根页/聊天/顶栏动作仍玻璃圆钮 + 单色图标。② **字号阶梯**：Hero 标题 18 semibold；设置 hub 17 regular；供应商/根页卡 16.5 semibold；选项/开关 16.5 medium；ControlBlock 16 medium；输入框 16 regular；Info 15.5；hub value 15 regular；副行/脚注 13.5 regular **textSecondary**（信息文字最低 secondary，textTertiary 只给装饰/chevron/占位）；chevron 13 medium；分组头 14 medium。③ **行高/内距**：hub 58、Option 58、Toggle 54/64、Info 52/62；sheet 容器 `HMSheetMetrics` **16/12/24/16/maxW640**；设置页 16/14/28/20/720；卡片 r22（分组）/r18（内卡/well/sheet 内卡 `HMMetrics.radiusM`）/r10（输入/小标签）；Hero 卡单列 26/20。④ **分隔线**：`HMSettingsDivider` `.row=46`（详情 22 glyph 列 14+22+10）默认、`.hub=56`（首页 30 tile 列 14+30+12）、`.control=14`、`.none`、`.exact`；详情页保持 46 不动，仅首页 hub 行间用 `.hub`。⑤ **sheet 顶栏**：导航式统一 leading 44pt `HMSheetCloseButton`（18 semibold xmark/accent/双层 Circle/plain/fixedSize/内置 Haptic；取消/关闭文字改为 × 并保留原 a11y 文案），trailing 只放确认/保存/操作；半屏自适应面板仍无关闭钮（下滑关）；沉浸式 viewer 右上 44 玻璃圆；导航式容器参数同上。⑥ **Hero 卡**：`HMSettingsHeroCard`（48 tile + 18 标题 + 14 副文 + 可空真实 Metric 行 + 状态行 minH46）用于扩展首页/配对扫码引导；`HMConnectionMonitorCard`（26/20、EKG）为数据页专属 Hero，登记为唯一 26/20 例外。⑦ **信息脚注**：`textSecondary` 13.5；`HMNotice` 保持 12 圆角；`hmSolidSheet` 0.72 画布暂保留，去留列入后续。⑧ 已套用：设置首页/详情共享组件、扩展 Hero、供应商卡、根页无模型卡、运行中图案页、3b/4/7（sheet/Form/配对）、线路延迟页（此前 Kimi Hero EKG 卡）。待套用：批 5 模式选择双端统一、批 6 欢迎页/图片预览/本机提示条、逐页验收表。
- **v1.5 修订（2026-12-31，build 120；Kimi 把关）**：根页/侧栏对齐彩色 tile + 大字号语言：① **来源行** 30×30 彩色 tile（本机 `laptopcomputer` 蓝、远程 `desktopcomputer` 靛）+ 标题 17（选中 semibold/未选 regular）、状态副行 14（本机就绪 6pt `success` 绿点 + 14 medium 绿字；远程延迟 14 medium monospacedDigit + 原分档色）；② **工作区行** `HMSidebarWorkspaceHeader`（本机/远程共用）：28×28 彩色 tile（r8/icon 14 semibold；真实工作区按名称 `HMIconPalette.providerColor(for:)` FNV 稳定取色，未分组/tray 恒 `HMIconPalette.gray`）、折叠 `folder`/展开 `folder.fill`、名称 16.5 medium textPrimary、计数 14 regular secondary、pin 12 secondary；③ **会话行**（`HMDrawerRowView`）无图标纯文字 16.5（当前 semibold/有状态 medium/普通 regular/归档 regular tertiary）；当前会话 `accentSoft` r10 底 + 3pt `accent`（ink）左胶囊竖条；运行环/未读/attention/删除进度/长按菜单保留；④ **节标题**：「工作区」/置顶组头统一 **15 medium textSecondary + `.isHeader`**，pin 12 + 计数 14 regular；⑤ **对齐**：`HMSidebarRowLayout`（左 12 + tile 28 + 间距 10 = 50pt）——工作区名与会话标题统一 x=50，会话行内 contentLeadingInset=28（18pt 运行环落在 tile 下方 gutter 不压竖条）；`HMSidebarEmptyHint` 14 regular secondary；⑥ 来源选中 `surfaceMuted` r10 + isSelected；底部两簇玻璃胶囊保持玻璃+单色（动作不彩色）；会话页：草稿条等底部列高度变化 → `ChatBottomFollow` roomShrankOnly + 48ms `force` 观察器在跟随中自动补滚、读历史不拉回；回到底部按钮滚动中 `isTimelineScrolling` 隐藏且不可点、停稳 0.15s 淡入；单条消息页脚「本轮用量 X tok」、底栏「会话 X tok」；标题/副标题 `.lineLimit(1)+.truncationMode(.tail)`、头部三控件间距 10。
- **v1.6 修订（2026-12-31，build 121）**：视觉批 6 收尾：本机提示条迁共享 `HMNotice(onClose:)`（原删除/新建失败 warning=琥珀、成功 success=trash 图标、6s/常驻/token 保留；自绘 14 圆角 banner 删除）；欢迎页模式/工作区胶囊与建议 chips 统一为 44pt 玻璃交互胶囊（`HMGlassCapsuleModifier(interactive: true)`，14 medium），picker 圆角 22（`HMMetrics.radiusL`）/maxW 300/行高 44/行标题 16.5 medium/节头 15 medium secondary/空态 14 secondary/禁用 chips 0.4 透明；图片预览关闭钮 44（`HMGlassChromeButton`）+ 4 处反馈动画 reduceMotion。发送行为作用域（非视觉、写入口径）：统一设置 / 本机、远程分开（独立于会话显示作用域）；统一=本机引擎 `ui-conversation.busyEnter` 镜像；分开=本机引擎 + App 本地远程偏好独立保存（切回统一再切分开仍恢复）；远程通过 `session/send mode=queue|steer` 下发、不改电脑端 DSH 设置；未支持宿主不承诺自动隐藏（真实口径）；composer 在 `store.isSending && supportsBusySend` 时显示既有「插话/排队」chip 与 `pendingBusyStrip`；busy 发送在途 `busySendInFlight` 时主按钮显示 Stop（`isSending && canStop`）或 44pt 进度占位。**预留槽位（Capability-gated，功能未接前不渲染、不放假数据）将在 v1.7「UI frozen」写入：审批卡（ApprovalSheet 结构）、Goal/Todo 条（bottomColumn 顺序）、子代理过程行/列表入口、排队条编辑；本地已有 ApprovalSheet/GoalBarView/TodoPanelView 随 122 全 App 验收对齐。**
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
