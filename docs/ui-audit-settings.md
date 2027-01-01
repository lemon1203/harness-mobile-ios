# 设置页 UI 重构前置审计：现状结构地图、问题清单与「仅 UI」重构方案

> 历史审计稿（build 107 基线）：行号/文件名可能已随后续拆分/删除漂移；当前事实以 `docs/ui-unification-audit.md` v1.13 与 `docs/source-map.md` 为准。


- 审计人：`frontend-ios-3`（只读代码审计；未改任何 Swift/JS/业务代码，未执行 git）
- 日期：2026-12-30
- 基线：build 107（`README.md:9,150`；`project.yml:12` 为 build 106 模板值，README 记录当前 build 107 含 `HMHeaderBlurView.swift` 等 7 项修复）
- 范围：`HarnessMobile/SettingsView.swift`、`SettingsDetailPages.swift`、`SettingsComponents.swift`、`SettingsTeaRoomPage.swift`、`SettingsNotificationsPage.swift`、`WebSearchSettingsView.swift`、`TaskNotificationSettingsSheet.swift`、`ExtensionsView.swift`、`ProvidersView.swift`、`SessionManagementView.swift`、`HMRootUtility.swift`、`AppSettings.swift`、`Theme.swift`、`ContentView.swift`（仅设置入口），及 `ChatStore+StatsPermission.swift` / `ChatStore+WebSearch.swift`（只读了解绑定）；参考 `_ref/opencode-mobile/ios/OpenCode/Settings/*`（分组/导航/样式）与 `docs/ui-baseline.md:25-55`（冻结基线）。
- 口径：只讨论 **UI / 交互呈现**；不提功能缺失与功能 bug（如远程设置未接、APNs 未接等见 `docs/ui-audit-capabilities.md`，不纳入本方案）。优先级：**P0** = 视觉/结构严重分叉，必须首批解决；**P1** = 高频可见不一致；**P2** = 细节打磨。

---

## 1. 现状结构地图

### 1.1 入口与覆盖层（根 → 设置）

```
ContentView.swift:18   @State private var utilitySheet: HMRootUtilitySheet?
ContentView.swift:266  根底部右胶囊「设置」→ onOpenSettings: { utilitySheet = .settings }
ContentView.swift:263  无模型引导卡 → onOpenProviders: { utilitySheet = .providers }
ContentView.swift:265  根底部右胶囊「扩展」→ onOpenExtensions: { utilitySheet = .extensions }
ContentView.swift:355  HMRootUtilityOverlay(selection: $utilitySheet, chat: chat, registry: registry)
HMRootUtility.swift:17-44      HMRootUtilitySheet: pairing / repairPairing(UUID) / extensions / settings / providers
HMRootUtility.swift:34-43      .page(chat:registry:) 映射：
                               .settings   → SettingsView(chat: chat)                       (L40)
                               .providers  → RootProvidersPage(chat: chat)                  (L41)
                               .extensions → ExtensionsView(chat: chat)                     (L39)
HMRootUtility.swift:74-151     HMRootUtilityOverlay：从右推入全屏覆盖层（progress 0→1、
                               hmDismissScreenAction 共享退出、Reduce Motion 淡入淡出、底层不卸载）
HMRootUtility.swift:47-69      RootProvidersPage：NavigationStack + SettingsModelProvidersPage
                               + 左栏 Button("返回", systemImage:"chevron.backward") + .hmInteractiveDismissOnSwipe()
```

### 1.2 设置中心完整页面树（每行文件:行）

```
SettingsView.swift:4-238  SettingsView（NavigationStack + ScrollView + VStack(spacing:20) + .navigationTitle("设置").large）
├─ L48-89   engineStatusCard（L95 置顶）：8pt 状态圆点 + 16pt semibold 标题 + 12.5/13pt 说明
│           + L74-83「重试连接」HMButtonStyle(.secondary,height:36) → chat.retryConfigure(launchURL:)
├─ L96-108  HMSettingsGroup("外观与阅读")
│           ├─ L97-101  hubLink「外观」value=settings.appearance.title
│           │          → SettingsAppearancePage(chat:)                  [SettingsDetailPages.swift:50-110]
│           └─ L103-107 hubLink「阅读与字号」value=settings.chatTextSize.title
│                      → SettingsReadingPage(chat:)                     [SettingsDetailPages.swift:114-149]
├─ L110-130 HMSettingsGroup("对话")
│           ├─ L111-117 hubLink「会话显示」value=按 activityDisplayScope 拼接的本机/远程摘要
│           │          → SettingsConversationDisplayPage(chat:)         [SettingsDetailPages.swift:153-337]
│           ├─ L119-123 hubLink「发送行为」value=chat.busyEnterMode.title
│           │          → SettingsSendingPage(chat:)                     [SettingsDetailPages.swift:341-461]
│           └─ L125-129 hubLink「默认权限」value=currentDefaultPermissionName
│                      → SettingsPermissionPage(chat:)                  [SettingsDetailPages.swift:465-611]
│                        └─ L499-510 .confirmationDialog("设置新会话默认权限？")
├─ L132-144 HMSettingsGroup("模型与内容")
│           ├─ L133-137 hubLink「模型与供应商」value=modelValue（"未配置"/"N 个模型"）
│           │          → SettingsModelProvidersPage(chat:)              [SettingsDetailPages.swift:38-46]
│           │            └─ ProvidersView(chat:, embedded:true)         [ProvidersView.swift:15-264]
│           │               ├─ L41-54 .sheet(editorRoute) → OfficialDeepSeekEditorView / ProviderEditorView
│           │               ├─ L55-66 .confirmationDialog("删除供应商？")
│           │               └─ L67-71 .alert("删除结果")
│           └─ L139-143 hubLink「图片与附件」value=settings.imageSendQuality.title
│                      → SettingsImageAttachmentsPage(chat:)            [SettingsDetailPages.swift:615-658]
├─ L146-152 HMSettingsGroup("数据")
│           └─ L147-151 hubLink「存储与会话」value="回收站 · 归档"
│                      → SettingsStoragePage(chat:)                     [SettingsDetailPages.swift:662-670]
│                        └─ SessionManagementContent(embedded:true)     [SessionManagementView.swift:35-696]
│                           ├─ L66-73 HMSegmentedPicker（回收站/归档）
│                           └─ L122-127 .sheet(purgeTarget) → TrashPurgeConfirmSheet (L716-846)
├─ L154-160 HMSettingsGroup("连接")
│           └─ L155-159 hubLink「茶话间」value=teaRoomEnabled ? "已启用":"未启用"
│                      → SettingsTeaRoomPage()                          [SettingsTeaRoomPage.swift:6-248]
├─ L162-176 HMSettingsGroup("系统", footer:"偏好保存在本机；会话与权限相关项以官方 DSH 设置为准。")
│           ├─ L163-169 hubLink「通知」value=notificationSummary
│           │          → SettingsNotificationsPage()                    [SettingsNotificationsPage.swift:4-241]
│           └─ L171-175 hubLink「诊断与关于」value=versionText
│                      → SettingsDiagnosticsPage(chat:)                 [SettingsDetailPages.swift:674-768]
└─ L188-192 toolbar 左栏 Button("返回", systemImage:"chevron.backward") → closeUtility()
   L196-200 .onAppear：chat.refreshBusyEnterSetting() / taskNotifications.refreshPermission() /
                        teaRoomEnabled = UserDefaults.standard.bool(forKey:"harness-mobile.tea-room.enabled.v1")
```

### 1.3 设置中心之外的同源设置面（共享组件，入口不动）

| 入口 | 页面 | 视觉骨架 |
|---|---|---|
| `HMRootUtilitySheet.providers`（无模型引导卡直达） | `RootProvidersPage` → `SettingsModelProvidersPage` → `ProvidersView` | 复用详情页内容 + 独立左返回按钮（`HMRootUtility.swift:47-69`） |
| `HMRootUtilitySheet.extensions`（根底部右胶囊） | `ExtensionsView`（`ExtensionsView.swift:4-94`）→ `WebSearchSettingsView(chat:)`（`WebSearchSettingsView.swift:4-632`） | `ExtensionsView` 自绘 Large Title；`WebSearchSettingsView` 使用 `SettingsDetailScaffold(title:)` + `HMSectionLabel` + `hmCard` |
| 工作区/会话菜单「任务提醒」 | `TaskNotificationSettingsSheet`（`TaskNotificationSettingsSheet.swift:4-183`） | `NavigationStack` + `HMSettingsGroup` + `.hmSolidSheet()` + `presentationDetents([.medium,.large])` |

### 1.4 共享设置组件与设计令牌

- `SettingsComponents.swift:4-15` `HMSettingGlyph`（16pt 灰阶、22pt 列宽）、`:18-54` `HMSettingsGroup`（13pt medium 节头 / 12pt tertiary 节脚 / `HMColor.surface` + `HMMetrics.radiusL` 22pt 无描边）、`:57-89` `HMSettingControlBlock`（14.5pt medium 标题 + 11.5pt tertiary 副标题 + 控件）。
- `SettingsDetailPages.swift:4-35` `SettingsDetailScaffold`（inline 标题、scrolls 分支 padding h16/top14/bottom32、maxWidth 720、`.background(HMColor.canvas.ignoresSafeArea())`）。
- `Theme.swift`：`HMColor`（10-63，canvas `#FFFFFF/#0C0C0D`、surface `#F5F5F6/#141416`、accent=ink）、`HMMetrics`（76-85，radiusL 22、pagePadding 16）、`HMFont`（95-107）、`HMButtonStyle`（215-264）、`HMIconTile`（461-474）、`HMDivider`（493-503）、`HMSectionLabel`（506-516）、`HMNotice`（552-598）、`HMStateCard`（601-640）、`HMSegmentedPicker`（643-686）。
- `AppSettings.swift:244-267`：22 个 UserDefaults key；`AppSettings.swift:271-339` @Published 绑定；`ChatStore+StatsPermission.swift:207,229,241` 与 `ChatStore+WebSearch.swift:147,160,178,210,226` 为官方设置写入/读取调用。

### 1.5 与 OpenCode 参考的观感差距（非逐像素要求）

- `_ref/opencode-mobile/ios/OpenCode/Settings/SettingsView.swift:60-150`：单一 `List` + `Section` 结构、连接卡置顶、Preference 集中分组、`SettingsRow` 统一渲染（彩色小方块图标 +  quiet value）。
- `_ref/opencode-mobile/ios/OpenCode/Settings/SettingsRows.swift:4-117`：`SettingsRow` / `SettingsMenuRow` / `SettingsIcon`（29×29 圆角 7 彩色底）；动态字号下自动从横排切竖排（L62-68）；值 + `chevron.up.chevron.down` 语义明确。
- `_ref/opencode-mobile/ios/OpenCode/Settings/SettingsPresentation.swift:15-70`：与主界面共享一套右推覆盖层 + 视差压暗 + `.accessibilityAction(.escape)`；我们已有同构 `HMRootUtilityOverlay`，无需替换。
- 我们的设计语言是单色无描边卡片（`Theme.swift:6-8`），**不照搬彩色图标底板**，只收敛分组/行规格/间距/状态呈现。

---

## 2. UI 问题清单

> 仅 UI/交互呈现；不含功能缺失与后端能力问题。每行给出文件:行证据、现象、仅 UI 建议与严重度。

| 编号 | 区域 | 文件:行证据 | 现象（UI/交互呈现） | 仅 UI 建议 | 优先级 |
|---|---|---|---|---|---|
| S01 | 茶话间页外壳 | `SettingsTeaRoomPage.swift:25-107` | 全仓唯一使用原生 `Form` 的设置二级页，且绕过 `SettingsDetailScaffold`：无 `HMColor.canvas` 背景、无 720pt 可读宽与 pagePadding、Section header/footer 与 TextField/Toggle 走系统默认样式；深色下 `Form` 的 grouped 背景与 `HMColor.canvas 0x0C0C0D`（`Theme.swift:12`）色阶分叉，是设置树里最刺眼的孤岛 | 改为 `SettingsDetailScaffold(title:"茶话间") { HMSettingsGroup + HMSettingControlBlock }`，字段与按钮用共享输入/危险按钮组件；`save()`/`disableAndClear()`/Key/通知文案一行不动（见 §4） | **P0** |
| S02 | 列表外壳分叉 | `SettingsView.swift:3,93,96-177`；`SettingsDetailPages.swift:4-35`；`ProvidersView.swift:78-152`；`SessionManagementView.swift:64-95`；`SettingsTeaRoomPage.swift:25` | 同一设置树并存 4 套容器：自绘 22pt surface 卡（`HMSettingsGroup`）、系统 `List.insetGrouped`（ProvidersView）、原生 `Form`（TeaRoom）、自定义 `ScrollView + LazyVStack`（SessionManagementContent）；首页注释写「iOS 原生 Large Title + inset grouped 列表」而实际是自绘卡片，维护认知错位 | 以 `HMSettingsGroup` / `HMColor.surface` 卡片家族为唯一视觉语言；嵌入式 `ProvidersView`/`SessionManagementContent` 只做边缘对齐（见 S03），改注释与文档口径（不改功能） | **P0** |
| S03 | 边距与容器对齐 | `SettingsDetailPages.swift:26-29,42-44,666-668`；`ProvidersView.swift:82,106,183`；`SessionManagementView.swift:72,88,91`；`SettingsView.swift:178-182` | `SettingsDetailScaffold(scrolls:false)` 分支不加水平 pagePadding 与 maxWidth；`ProvidersView` List 行 inset 为 4pt（`L82,106,183`）、`SessionManagementContent` 自己加 16pt 与 maxWidth 700（`L72,88,91`）、其余详情页 16pt/720pt；设置页左右边距在 4/14/16/20pt 间漂移，标题与卡片不对齐 | 给 scaffold 的 `scrolls:false` 分支与所有嵌入子视图统一 `HMMetrics.pagePadding=16` + `maxWidth=720`；`ProvidersView` 行 inset 从 4pt 调至 16pt 对齐 `HMSettingsGroup` 内边距，保持 `.listStyle(.insetGrouped)` 与 swipeActions 不变 | **P0** |
| S04 | hub 行与选项行规格 | `SettingsView.swift:208-237`；`SettingsDetailPages.swift:73-99,538-570`；`SettingsNotificationsPage.swift:204-225`；`TaskNotificationSettingsSheet.swift:116-142` | 首页 hubLink 50pt / 16pt glyph / 16pt regular 标题 / 15pt regular 值 + `minimumScaleFactor(0.8)`；外观选项行 54pt / accent glyph + ✓；通知 toggle 行 54pt / 15pt regular + 12pt tertiary；权限选项行 30pt 图标 + 15pt medium + 12pt 说明；目标级 sheet toggle 56pt / 15pt medium。同一列表家族至少 4 套行规格，关键入口层级不突出 | 抽 `HMSettingsHubRow`/`HMSettingsOptionRow`/`HMSettingsToggleRow`/`HMSettingsInfoRow`，统一 52–54pt、15–15.5pt 标题、13pt 次级值、12pt 说明、12.5pt chevron；图标尺寸按 Hierarchie 固定两档（22pt 列表列 / 30–34pt 卡片头） | P1 |
| S05 | 分隔线 inset 魔数 | `SettingsComponents.swift:17`；`SettingsView.swift:102,118,124,138,170`；`SettingsDetailPages.swift:104,251,261,372,375,380,399,494,636,720,742,744`；`SettingsNotificationsPage.swift:54,76,90,134,167,169,192,195,198`；`SettingsTeaRoomPage.swift:66` | `HMDivider(leadingInset:46)` 散落 20+ 处，46 = 14+22+10 的硬编码；`HMSettingControlBlock` 内部分隔用 14pt，说明/信息行用 46pt，`SettingsTeaRoomPage` 用 0pt。行规格一改全部错位，分隔线长短参差 | 定义 `HMSettingsDivider`（从共享行 padding/icon/spacing 计算 inset，或由行组件自带底部分隔）；全部替换字面量 46/14/0，保持视觉语义不变 | P1 |
| S06 | 首页信息架构 | `SettingsView.swift:96-177`（尤其 L111-117、L154-160、L162-176） | 六组「外观与阅读 / 对话 / 模型与内容 / 数据 / 连接 / 系统」中，「茶话间」独占「连接」而引擎状态卡在页顶、「通知」归「系统」；「会话显示」摘要在窄屏拼接本机/远程四段值后 `minimumScaleFactor(0.8)` 缩成极小字，首页可读性差；与 OpenCode「连接状态置顶 + 偏好集中」结构有差距 | 只改分组标题/顺序（行集合、跳转、value 文案语义不动）：引擎卡 →「模型与连接」（模型与供应商、茶话间）→「外观与阅读」→「对话与权限」→「内容与附件」→「数据与存储」→「通知与关于」；首页「会话显示」改用短摘要（如"统一 · 详细"），完整主机/远程状态留给详情页 | P1 |
| S07 | 页面标题与返回样式 | `SettingsView.swift:185-192`；`HMRootUtility.swift:53-65`；`ExtensionsView.swift:63-70`；`SettingsDetailPages.swift:32-33`；`SettingsTeaRoomPage.swift:108-109` | 一级 utility 页中「设置」「扩展」为 Large Title + 左栏 Button("返回", systemImage:"chevron.backward")，`RootProvidersPage` 为 inline + "返回, chevron.backward"，文字与图片顺序也不一致；详情页统一 inline + 系统返回；`SettingsTeaRoomPage` 自行声明 `.navigationTitle/.inline` 与 scaffold 重复 | 统一一级 utility 返回按钮样式（统一图标在前/中文 accessibilityLabel），RootProvidersPage 标题模式按层级定；TeaRoom 标题交回 `SettingsDetailScaffold`，删除重复 `.navigationTitle`；不改 `.hmEnableInteractivePop()` / `.hmInteractiveDismissOnSwipe()` / `hmDismissScreenAction` | P1 |
| S08 | 成功/状态反馈样式 | `SettingsSendingPage.swift:374-394`；`SettingsDiagnosticsPage.swift:719-734`；`SettingsTeaRoomPage.swift:99-106`；`SessionManagementView.swift:133-165`；对比 `HMNotice` (`Theme.swift:552-598`) | 同类「操作成功」至少 3 种呈现：手绘绿勾+12.5pt 文本行（Sending/Diagnostics）、彩色裸 `Text`（TeaRoom）、`HMNotice`（Permission/Notifications/WebSearch）；SessionManagement 又是带关闭圆钮的第四种 banner。圆角/底色/图标/字重均不同 | 所有成功/警告/错误/信息统一走 `HMNotice`；需要关闭能力时抽取 `HMSettingsStatusNotice`（包装 `HMNotice` + 可选 26pt 关闭圆钮），文案与触发时机不动 | P1 |
| S09 | Toggle 行样式 | `SettingsDetailPages.swift:239-250`；`SettingsNotificationsPage.swift:204-225`；`TaskNotificationSettingsSheet.swift:116-142` | 「标题+说明+Toggle」出现两套规格：前者 14.5pt medium + 动态 11.5/12pt 说明 + `.tint(HMColor.textPrimary)` + 无 minHeight；后两者 15pt regular/medium + 12pt tertiary + `.tint(HMColor.accent)` + minHeight 54/56。虽然 `accent==ink`，字重/色阶/行高不一致 | 统一 `HMSettingsToggleRow`（minHeight 54、15pt medium、12pt secondary、`Toggle.tint(HMColor.accent)`、`.accessibilityLabel(title)`），调用方只传 title/subtitle/binding | P1 |
| S10 | 文本输入控件 | `SettingsTeaRoomPage.swift:27-40`；`WebSearchSettingsView.swift:310-318,339-351` | TeaRoom 走系统 Form 默认 TextField，WebSearch 走 `.textFieldStyle(.roundedBorder)`（浅色白底+系统描边，深色高对比边框），均与 HM「`HMColor.field` + 无描边 + 10pt 圆角」输入风格冲突 | 增加 `HMSettingsTextField` / `HMSettingsSecureField`（`HMColor.field` 背景、`radiusS 10`、14pt、padding 11–12、`keyboardType`/`textContentType`/`textInputAutocapitalization` 由调用方逐项透传），保证键盘与 autocapitalization 设置不变 | P1 |
| S11 | 网页搜索设置页语言 | `WebSearchSettingsView.swift:59-87,115-220,222-273,410-454` | 632 行长页完全使用 `HMSectionLabel` + 独立 `hmCard(radius:14)` + 8pt/10pt/12pt 混合间距 + 2 列测试按钮网格，未使用 `HMSettingsGroup`/`HMSettingControlBlock`；11.5pt tertiary 长说明密集堆叠，provider 选项、engineOrder、apiKey、testReport 四套卡片语言，视觉层级弱 | 拆为 4 个 `HMSettingsGroup`（搜索提供方 / 获取提供方 / 自建搜索 / 连接测试），provider 选项改统一 `HMSettingsOptionRow`（或保持单选用 checkmark circle 但统一 22pt 圆角与 padding），说明文字改为组脚 12pt tertiary；所有 `picker`/`save`/`test` 按钮 action 与 `engineOrder` 不变（见 §4 异步风险） | P1 |
| S12 | 顶部引擎状态卡 | `SettingsView.swift:48-89` | 8pt 圆点 + 16pt semibold + 12.5/13pt 说明 + 行尾 36pt 高「重试连接」按钮，在窄屏与最多 4 行 `lineLimit(4)` 错误文案并排挤压；卡片与下方 22pt surface 分组视觉权重相同，抢焦点；按钮高 36pt 低于 44pt 触达规范 | 纳入 `HMSettingsStatusCard`（22pt 圆角、16pt padding、15pt semibold 标题、12.5pt secondary 说明、状态点 8pt、按钮最小 44pt 热区，宽度不足时按钮换行到底部右对齐）；`chatFailureText`/`retryConfigure` 绑定与 `.disabled` 条件不变 | P1 |
| S13 | 危险操作呈现 | `SettingsTeaRoomPage.swift:68-80`；`ProvidersView.swift:128-137`；`SessionManagementView.swift:716-846`；`SettingsPermissionPage.swift:499-510`；`WebSearchSettingsView.swift:77-86` | 危险操作样式分散：Form `Button(role:.destructive)` 居中红字、swipeActions 红底、独立全屏确认 sheet、`.confirmationDialog` 红色按钮；缺少统一的「危险操作独立分组」视觉语言 | 统一危险项配色/圆角/分组（`HMColor.danger.opacity(0.11)` 底 + `HMButtonStyle(kind:.destructive)` 或红色文字行），**但保留各页现有确认形态**（sheet 仍 sheet、dialog 仍 dialog、swipeActions 仍 swipeActions），不改确认文案 | P1 |
| S14 | 组间距与顶部留白 | `SettingsView.swift:94,179-180`；`SettingsDetailPages.swift:20-23,57,120,159,357,485,621,688`；`SettingsNotificationsPage.swift:11`；`TaskNotificationSettingsSheet.swift:25,47-48` | 首页 VStack spacing 20 / top 8 / bottom 28；详情页 spacing 22（多数）/ 14（权限页）/ top 14 / bottom 32；目标提醒 sheet spacing 16 / top 12 / bottom 24。进入不同设置页时首卡与标题间距 8/12/14 跳动 | 统一页面容器：section spacing 20、top 14、bottom 28、水平 16、maxWidth 720；组头/组脚沿用 `HMSettingsGroup` 的 13pt medium / 12pt tertiary、leading 18 | P1 |
| S15 | 状态消息堆叠与常驻 | `SettingsSendingPage.swift:345-346,374-394`；`SettingsPermissionPage.swift:468-469,513-529`；`WebSearchSettingsView.swift:63,177-178,206-207,423`；`SettingsTeaRoomPage.swift:20-21,99-106` | 成功/错误分别由不同 `@State` 常驻渲染，Sending 页 `busyError ?? chat.busyEnterError` 与 `busyNotice` 可同屏出现，WebSearch 的 `providerSuccess`/`customSuccess`/`testError` 也无统一槽位；视觉上多条卡片堆叠且不会自动收敛 | 仅做**展示层单槽位**：按 error > warning > success 优先级渲染一条 `HMSettingsStatusNotice`，保持所有 State 变量、赋值顺序与文案完全不变；不新增自动消失（行为变化见开放问题 5） | P1 |
| S16 | 深色模式一致性 | `SettingsTeaRoomPage.swift:25`；`ProvidersView.swift:147-150`；`WebSearchSettingsView.swift:317,350`；`Theme.swift:12-13` | `Form` / `List.insetGrouped` 使用系统 grouped 背景（深色约 `#1C1C1E` 系），与 `HMColor.canvas #0C0C0D`、`HMColor.surface #141416` 形成可见色块阶差；`.roundedBorder` TextField 边框与 `HMColor.hairline #2E2E32` 不一致；TeaRoom 无显式 canvas 背景 | 统一使用 `HMColor.canvas`/`surface`/`field`/`hairline` 动态令牌，消除系统 material grouped 底色；深/浅各截屏比对 | P1 |
| S17 | 图标规范 | `SettingsComponents.swift:4-15`；`TaskNotificationSettingsSheet.swift:82-85`；`ProvidersView.swift:160,224`；`SessionManagementView.swift:760`；对比 `_ref/.../SettingsRows.swift:105-117` | 同一 App 内设置图标出现 16pt/22pt 列（`HMSettingGlyph`）、30pt/12pt、34pt/13pt（`HMIconTile`）、38pt/16pt；WebSearch 与 TeaRoom 无图标；OpenCode 用统一 29×29 彩色底板 | 定两档规范：列表行 16pt/22pt 单色灰阶（选中或语义态用 `HMColor.accent`/`warning`/`danger`），卡片头 34pt/15pt；**不引入彩色底板**以保持 `Theme.swift:6-8` 单色语言 | P2 |
| S18 | 字体阶梯 | `SettingsView.swift:223-230`；`SettingsDetailPages.swift:77-82,247-258,541-551,704-708`；`WebSearchSettingsView.swift:110-113,232,256-258,320-324` | 设置页混用 11 / 11.5 / 12 / 12.5 / 13 / 13.5 / 14 / 14.5 / 15 / 15.5 / 16 / 17 / 18pt，同级说明文字在三页分别 11.5/12/12.5pt | 收敛为 4 档（标题 15.5/15 medium、正文 14、说明/组脚 12、微标签 11），数字继续 `.monospacedDigit()`，不改任何文案 | P2 |
| S19 | 选中态语言 | `SettingsDetailPages.swift:87-94,555-565`；`WebSearchSettingsView.swift:151-153` | 三种选中表达：accent 图标 + 13pt bold ✓（外观）、13pt bold ✓ + 30pt 权限图标（权限）、`checkmark.circle.fill`/`circle` 17pt（WebSearch provider） | 统一为「accent 图标 + 13pt bold ✓ + 可选 `HMColor.accentSoft` 轻底」，保留 `.accessibilityAddTraits(.isSelected)` | P2 |
| S20 | 禁用态表达 | `SettingsDetailPages.swift:258-259,271-272`；`SettingsSendingPage.swift:369-370`；`WebSearchSettingsView.swift:127,171,188,217,370`；`TaskNotificationSettingsSheet.swift:170-171` | 禁用透明度 0.4 / 0.45 / 0.55 / 0.6 混用，部分只 `.disabled` 不变色，深色下可读性不一致 | 统一 `.disabled(cond).opacity(cond ? 0.45 : 1)`；保留所有 disabled 条件表达式 | P2 |
| S21 | 无障碍标签口径 | `SettingsView.swift:236`；`SettingsNotificationsPage.swift:50-51`；`SettingsDetailPages.swift:766`；`SettingsTeaRoomPage.swift:32-40` | hubLink 自定义 `"\(title)，当前\(value)"` 覆盖系统标签；通知权限行 `.accessibilityElement(children:.combine)` + 自定义 label 可能吞掉 badge 副值；选中行只有外观/权限补 `.isSelected`，WebSearch provider 未补；部分 `infoRow` combine 与 label 混用 | 统一：行标签 = 标题 + "，当前" + 值（若有），选中补 `.isSelected`，装饰图标继续 `.accessibilityHidden(true)`；补齐选项行 `.isSelected`，保持中文文案 | P2 |
| S22 | 可读最大宽度 | `SettingsView.swift:181`；`SettingsDetailPages.swift:23`；`TaskNotificationSettingsSheet.swift:49`；`SessionManagementView.swift:91,736`；`ExtensionsView.swift:59` | 720 / 640 / 700pt 三种 maxWidth，iPad 横屏下三级页面左右宽度跳动 | 统一 720pt（与首页及 scaffold 现状一致；如需与 `HMMetrics.readableWidth=760` 对齐需 lead 确认） | P2 |
| S23 | 权限/通知状态词表 | `SettingsView.swift:13-20`；`SettingsNotificationsPage.swift:105-111` | 首页 `notificationSummary` 用「未开启/系统已关闭/待授权/已开启」，通知页 badge 用「系统已允许/系统已关闭/待授权」，同一状态两种呈现词 | 本轮**仅记录**，不改文案（文案语义属开放问题 6，需 lead 确认后再单独调整） | P2 |
| S24 | 组头/组脚规范推广 | `SettingsComponents.swift:30-52`；`WebSearchSettingsView.swift:109-113,231-235,320-324`；`SettingsTeaRoomPage.swift:43-47,83-85,95-97` | `HMSettingsGroup` 已有 13pt medium 节头 / 12pt tertiary 节脚（leading 18、lineSpacing 2），但 WebSearch/TeaRoom 各自手写 12.5pt semibold / 11.5pt regular / 13pt semibold 标题和散落说明 | 把 `HMSettingsGroup` 的 header/footer 规范推广到所有二级页，正文说明统一进 footer 或 `HMSettingControlBlock.subtitle` | P2 |

**统计：P0 = 3（S01–S03） / P1 = 13（S04–S16） / P2 = 8（S17–S24），共 24 条。**

### Top 5 主要问题

1. **S01 P0**：`SettingsTeaRoomPage` 原生 `Form` 孤岛，深色与设置树其余页面色阶/控件完全分叉。
2. **S02 P0**：同一设置树 4 套列表外壳（自绘卡 / `List.insetGrouped` / `Form` / `LazyVStack`），且首页注释与实现不符。
3. **S03 P0**：`SettingsDetailScaffold(scrolls:false)` 与嵌入页边距 4/16/20pt 漂移，标题与卡片不对齐。
4. **S04 P1**：首页 hub 行与详情页选项/toggle/权限行四套规格，图标、字号、行高、选中态不统一。
5. **S06 P1**：首页六组信息架构与能力归属错位（茶话间独占「连接」、通知在「系统」、会话显示长摘要缩放失真）。

---

## 3. 推荐重构方案与布局（仅 UI）

### 3.1 信息架构（推荐方案 A：保守重排，零入口增删）

保持 `engineStatusCard` 置顶；只调整首页分组标题与行的归属顺序，**每行标题、value 文案生成逻辑、跳转目标、所有详情/弹层入口完全不变**：

```
┌─ NavigationStack + .navigationTitle("设置").large + 左返回 ─────────────┐
│ [HMSettingsStatusCard]  引擎运行中 / 连接失败 + 重试连接（原样）        │
│ ── 模型与连接 ──────────────────────────────────────────────           │
│    模型与供应商 (N 个模型 / 未配置)  ›                                 │
│    茶话间 (已启用 / 未启用)          ›                                 │
│ ── 外观与阅读 ──────────────────────────────────────────────           │
│    外观 (跟随系统/浅色/深色)         ›                                 │
│    阅读与字号 (小/标准/大/特大)      ›                                 │
│ ── 对话与权限 ──────────────────────────────────────────────           │
│    会话显示 (短摘要)                 ›                                 │
│    发送行为 (排队/插话)              ›                                 │
│    默认权限 (当前默认名)             ›                                 │
│ ── 内容与附件 ──────────────────────────────────────────────           │
│    图片与附件 (标准/高质量)          ›                                 │
│ ── 数据与存储 ──────────────────────────────────────────────           │
│    存储与会话 (回收站 · 归档)        ›                                 │
│ ── 通知与关于 ──────────────────────────────────────────────           │
│    通知 (未开启/系统已关闭/待授权/已开启) ›                            │
│    诊断与关于 (1.0.0 (107))           ›                                │
│ footer: 偏好保存在本机；会话与权限相关项以官方 DSH 设置为准。          │
└────────────────────────────────────────────────────────────────────────┘
```

> 「网页搜索与获取」仍留在 `ExtensionsView` 内（入口路径不变）；`RootProvidersPage` 仍直达「模型与供应商」。方案 B（保守分组名不动，只做样式统一）见开放问题 1。

### 3.2 视觉与组件规范（全部基于 `Theme.swift` 现有 token，不新增颜色）

| 元素 | 规范 |
|---|---|
| 页面容器 | `HMColor.canvas.ignoresSafeArea()`；水平 `HMMetrics.pagePadding=16`，top 14，bottom 28，section spacing 20，`maxWidth=720`（`SettingsDetailScaffold` 与首页一致） |
| 分组 | `HMSettingsGroup`：header 13pt medium / `textSecondary` / leading 18；footer 12pt regular / `textTertiary` / leading 18 / lineSpacing 2；容器 `HMColor.surface` + `radiusL 22` 无描边 |
| hub 行 | `HMSettingsHubRow`：minHeight 52，padding h14；16pt `HMSettingGlyph` 灰阶（22pt 列）+ 10pt；标题 15.5pt regular `textPrimary`；值 13pt regular `textSecondary` trailing `lineLimit(1).minimumScaleFactor(0.8)`；`chevron.right` 12.5pt medium `textTertiary`；`.accessibilityLabel("\(title)，当前\(value)")` |
| 选项行 | `HMSettingsOptionRow`：minHeight 54，padding h14；16pt glyph（选中 `HMColor.accent`）+ 15pt medium 标题 + 11.5pt tertiary 说明；右侧 13pt bold ✓（选中，16×16）+ 未选中 `Color.clear.frame(width:16,height:16)`；`.accessibilityAddTraits(.isSelected)` |
| 开关行 | `HMSettingsToggleRow`：minHeight 54，padding h14/v11；15pt medium 标题 + 12pt secondary 说明 + `Toggle.tint(HMColor.accent).labelsHidden()` + `.accessibilityLabel(title)` |
| 信息/规格行 | `HMSettingsInfoRow`：minHeight 48，padding h14；14.5pt regular 标题 + 12.5pt secondary trailing（数值 `.monospacedDigit()`），`.accessibilityElement(children:.combine)` |
| 分隔 | `HMSettingsDivider`：默认 `leadingInset = 14 + 22 + 10 = 46`（由共享行 token 计算，不再写魔数）；控制块内部用 `leadingInset = 14`；仅 0.5pt `HMColor.hairline` |
| 状态/反馈 | `HMSettingsStatusNotice`：包装 `HMNotice`，单槽位按 error > warning > success > info 选择；可选 26pt 关闭圆钮（沿用 `SessionManagementView.swift:146-158` 样式），文案不变 |
| 输入框 | `HMSettingsTextField` / `HMSettingsSecureField`：`HMColor.field` 背景、`radiusS 10`、14pt、`padding(.horizontal,12)`、minHeight 44；`keyboardType`/`textContentType`/`textInputAutocapitalization`/`autocorrectionDisabled` 全部由调用方原样透传 |
| 危险操作 | `HMSettingsDangerSection`：`HMColor.danger.opacity(0.11)` 底 + `radiusL 22` + 13pt medium `HMColor.danger` 节头 + `HMButtonStyle(kind:.destructive)`；**不改确认弹层形态** |
| 导航 | 保留 `HMRootUtilityOverlay` 右推；首页 Large Title + 左返回；`RootProvidersPage` 左返回按钮统一为图标在前；二级页保持 `SettingsDetailScaffold(.inline)` 系统返回 + `.hmEnableInteractivePop()` |
| 深色/无障碍 | 仅用 `HMColor` 动态令牌，禁系统 `Form`/`List` 默认底色；保留全部 `HMHaptics`、`Reduce Motion` 动画分支、`accessibilityLabel/Hint/Traits`；Disabled 统一 `opacity(0.45)` |

### 3.3 组件与文件级计划（方案，未实施）

| 文件 | 计划动作 | 边界 |
|---|---|---|
| **新增** `HarnessMobile/SettingsUIKit.swift` | 放 `HMSettingsHubRow` / `HMSettingsOptionRow` / `HMSettingsToggleRow` / `HMSettingsInfoRow` / `HMSettingsDivider` / `HMSettingsStatusNotice` / `HMSettingsStatusCard` / `HMSettingsTextField` / `HMSettingsDangerSection` 与行 token 常量；仅 `import SwiftUI` | 纯 UI 组件，无 `@EnvironmentObject`、无 store/key |
| `SettingsComponents.swift` | 保留 `HMSettingGlyph` / `HMSettingsGroup` / `HMSettingControlBlock` 现有签名（所有调用方零改）；可选把 token 常量集中到此文件 | 不改 struct 名/参数 |
| `SettingsView.swift` | `hubLink` 代理到 `HMSettingsHubRow`；`engineStatusCard` 外包 `HMSettingsStatusCard`；调整分组顺序/标题与「会话显示」短摘要；修 L3 注释 | **不动** `@Environment*`、`.onAppear` 三项刷新、`teaRoomEnabled` 读取、所有 destination 闭包 |
| `SettingsDetailPages.swift` | 逐页把行实现替换为共享组件；`SettingsSendingPage`/`SettingsDiagnosticsPage` 绿勾行换 `HMSettingsStatusNotice`；`SettingsPermissionPage` 选项行换 `HMSettingsOptionRow` | **不动** `@State`、`.task`、`.confirmationDialog`、Binding 构造、`chat.*`/`settings.*` 调用与 `HMHaptics` 顺序 |
| `SettingsNotificationsPage.swift` | `toggleRow`/`infoRow`/权限状态行换共享组件；全部 `HMNotice` 保留原位 | **不动** `.task`/`.onChange(scenePhase)`/`masterBinding`/`categoryRow` 的 `preferences.*` 调用与权限请求 |
| `SettingsTeaRoomPage.swift` | `Form` → `SettingsDetailScaffold + HMSettingsGroup + HMSettingControlBlock + HMSettingsTextField + HMSettingsDangerSection`；删除重复 `.navigationTitle/.navigationBarTitleDisplayMode`；保留 `.onAppear { load() }` | **逐字保留** `Key`、`defaultURL/defaultUsername`、全部 `@State`、`normalizedURL`、`dataRoot`、`writeProtectedJSON`、`save()`、`disableAndClear()`、`notice`/`noticeIsError` 与所有文案 |
| `WebSearchSettingsView.swift` | 四组 `HMSettingsGroup` 重构视觉层；`sectionHeader`/`providerOptionRow`/`engineOrderRow`/`engineConfigCard`/`testButton`/`testReportView` 换共享卡片与状态组件 | **不动** 15 个 `@State`、`.task`+`.onAppear` 双 load、`.confirmationDialog`、5 个 `chat.*` 异步方法与 `providerLabel` |
| `ProvidersView.swift` | 仅边距/圆角/行内 padding 对齐（4→16pt）；`sectionHeader` 间距统一 | 不动 `List.insetGrouped`/`swipeActions`/`.sheet`/`.confirmationDialog`/`.alert`/`reload()`；可延后到批次 4 |
| `SessionManagementView.swift` | `noticeBanner` 换 `HMSettingsStatusNotice`；嵌入态 pagePadding/maxWidth 与 scaffold 对齐（700→720） | 不动 `SessionManagementContent` 异步加载/分页/`.sheet(purgeTarget)`/`TrashPurgeConfirmSheet`；可延后到批次 4 |
| `TaskNotificationSettingsSheet.swift` | `toggleRow` 换 `HMSettingsToggleRow`（P2 可选） | 不动 `save()`/`clearOverride`/`presentationDetents`/`.hmSolidSheet()` |
| `ExtensionsView.swift` | 仅返回按钮样式与卡片 padding 对齐（P2 可选） | 不动 summary 与 `loadWebSearchSettings()` |
| `HMRootUtility.swift` | 仅 `RootProvidersPage` 返回按钮样式统一（P1） | 不动 `HMRootUtilityOverlay` 动画、`progress`/`unmountToken`、`hmDismissScreenAction` |

---

## 4. 功能保持边界与回归清单

### 4.1 不可变边界（重构禁止触碰）

1. **入口与导航**：`ContentView.swift:263-266,355`；`HMRootUtility.swift:17-44,74-151`；`SettingsView.swift:96-177` 全部 11 个 `hubLink` 目标；`RootProvidersPage` 直达路径；`ExtensionsView → WebSearchSettingsView` 路径；`TaskNotificationSettingsSheet` 入口。
2. **持久化 key**：`AppSettings.swift:246-267` 全部 22 个 key；`SettingsTeaRoomPage.swift:7-11` 三个 key 与 `KeychainStore.readTeaRoomPassword/saveTeaRoomPassword`；`TaskNotificationPreferences` 内部 key；`NodeHost` 启动配置。
3. **绑定与 store 调用**：`SettingsView.swift:196-200` 的三个 `.onAppear` 刷新；`AppSettings` 所有 `@Published` 与 `Binding(get:set:)`（`SettingsDetailPages.swift:197-203,210-232,314-322,348-353`）；`chat.setBusyEnterMode`、`chat.refreshBusyEnterSetting`、`chat.setDefaultPermission`、`chat.retryConfigure`、`chat.loadProviderConfigs`、`chat.deleteProviderConfig`、`chat.loadWebSearchSettings`、`chat.saveWebProviders`、`chat.saveWebSearchFreeConfig`、`chat.clearWebSearchEngineKey`、`chat.testWebSearchKeys`、`Diagnostics.copyToPasteboard`、`notifications.refreshPermission/requestPermission/openSystemSettings`、`preferences.setMasterEnabled/setDefaultEnabled/saveOverride/clearOverride`。
4. **弹层形态**：`.confirmationDialog("设置新会话默认权限？")`（`SettingsDetailPages.swift:499`）、`.confirmationDialog("删除供应商？")` + `.alert("删除结果")`（`ProvidersView.swift:55-71`）、`.confirmationDialog(clearDialogTitle)`（`WebSearchSettingsView.swift:77-86`）、`TrashPurgeConfirmSheet`（`SessionManagementView.swift:716-846`）、`.hmSolidSheet()` + `presentationDetents`（`TaskNotificationSettingsSheet.swift:70-72`）。**不换成自定义弹层，不改按钮 role 与文案**。
5. **文案与语义**：所有中文标题、value、footer、错误/成功/警告文案、accessibilityLabel/Hint 语义；默认值（如 `SettingsTeaRoomPage.defaultURL/defaultUsername`）；`HMHaptics` 调用点（select/tap/success/error）与 `Reduce Motion` 动画条件。
6. **顺序依赖**：`WebSearchSettingsView.swift:75-76` `.task` + `.onAppear` 双触发与 `guard !loading`；`SettingsNotificationsPage.swift:18-25` `.task` + `.onChange(scenePhase)`；`SettingsView.swift:196-200` `.onAppear` 刷新 `teaRoomEnabled`；`HMRootUtilityOverlay` 的 `Task.yield()` 进动画与 `unmountToken` 卸载时序。

### 4.2 验收清单

**截屏项（浅色 + 深色 + iPhone/ iPad，必要时 Dynamic Type XXL）**
- [ ] 设置首页（含顶部引擎状态卡：运行中 / 连接失败 + 重试按钮）
- [ ] 外观、阅读与字号、会话显示（统一/分开两态）、发送行为（保存中/成功/失败）、默认权限（含确认 dialog）
- [ ] 模型与供应商（嵌入 `ProvidersView`）、图片与附件、存储与会话（回收站空态/列表/归档/彻底删除确认 sheet）
- [ ] 茶话间（未启用/已启用/保存成功/保存失败/键盘弹出）
- [ ] 通知（系统已允许/待授权/已关闭、任务提醒总开关开+权限未允许 warning）
- [ ] 诊断与关于（复制日志前后）、扩展页 → 网页搜索与获取（加载中/提供方选中/自建配置/测试报告/清除 Key dialog）
- [ ] 目标级 `TaskNotificationSettingsSheet`（总开关开/关、有/无覆盖）
- [ ] Reduce Transparency / Increase Contrast / Reduce Motion 各一项

**交互回归项**
- [ ] 底部「设置」→ 首页 → 每个 hubLink 进入与返回（按钮 + 左滑返回 + 覆盖层右滑退出），底层会话保持挂载
- [ ] 无模型引导卡直达「模型与供应商」返回路径不变
- [ ] 外观/字号/会话显示/图片质量切换后即时生效且退出重进设置保持
- [ ] 发送行为保存成功/失败回读与错误显示；默认权限高风险二次确认与保存失败保留旧值
- [ ] 茶话间 URL/用户名/密码输入、保存写 `tea-room.json`/`network-policy.json`、留空密码沿用、停用并清除、返回设置首页「已启用/未启用」刷新
- [ ] 通知权限请求、跳转系统设置、总开关与三类默认开关、目标级 sheet 保存/恢复跟随全局
- [ ] WebSearch 提供方保存、自建配置保存、引擎上下移、清除 Key 二次确认、测试连接报告与额度提示
- [ ] 存储与会话：回收站/归档切换、下拉刷新、彻底删除确认 sheet
- [ ] 诊断与关于：复制运行日志
- [ ] 无障碍：VoiceOver 标题/当前值/选中态、44pt 热区、`HMHaptics` 不重复、键盘不遮挡输入框

### 4.3 易回归风险

| 风险 | 位置 | 说明与缓解 |
|---|---|---|
| **最大风险：TeaRoom `Form → ScrollView` 的键盘与输入焦点行为改变** | `SettingsTeaRoomPage.swift:25-47,99-106` | `Form` 自带系统键盘避让与单元格焦点滚动；改自绘 `ScrollView` 后出现键盘遮挡 URL/用户名/密码或保存按钮的可能，且 `SecureField` 占位符随密码变化。缓解：保留 `textContentType`/`keyboardType`、逐字段实机键盘验证、必要时仅在 TeaRoom 页使用 `.ignoresSafeArea(.keyboard)` 反转与安全区 padding（需真机验证后才定） |
| WebSearch 异步与双加载 | `WebSearchSettingsView.swift:36-58,75-76,520-539` | `.task` + `.onAppear` 双调用依赖 `guard !loading`；5 个写/测任务有各自 `saving*/testingEngine` 守卫；重构时不可改动 `@State` 生命周期、`load()` 中 `selected*Initialized` 与 `apiKeyInputs = [:]` 清空时机 |
| 通知权限与 scenePhase | `SettingsNotificationsPage.swift:18-25,147-157` | 权限系统弹窗时机与 `TaskNotificationPreferences.masterEnabled` 写入顺序强耦合，改 UI 时不要把 `requestPermission()` 挪进按钮动画闭包 |
| 嵌入式 List / ScrollView 的边距与下拉刷新 | `ProvidersView.swift:147-151`、`SessionManagementView.swift:79-94` | 修改 `.listRowInsets` 或外层 padding 会影响 swipeActions 视觉与 `.refreshable` 触发区 |
| `HMRootUtilityOverlay` 动画与 `hmDismissScreenAction` | `HMRootUtility.swift:74-151` | 只改 `RootProvidersPage` 按钮外观，不动 `progress`/`unmountToken`/`Task.yield()` 时序，否则覆盖层首帧闪烁或退出卡死 |
| 首页 `teaRoomEnabled` @State 镜像 | `SettingsView.swift:11,155-159,199` | 仅 `.onAppear` 读取 UserDefaults；重构不可改成 `@AppStorage` 或移除 `.onAppear`，否则从茶话间返回后摘要不刷新 |
| `check.py` 静态规则 | `tools/dev_checks/check.py:242-465` | 新增组件若声明 `private` 顶层类型并被非 private 成员签名引用会 FAIL；全部新组件用 `internal` |

---

## 5. 开放问题（附推荐选项）

| # | 问题 | 推荐选项 | 备选与影响 |
|---|---|---|---|
| 1 | `docs/ui-baseline.md:25-40` 明确「设置：原生 Large Title + inset grouped 列表 / 所有入口进入原生完整二级页」并标注「已冻结（不再整体重做）」；本轮是否允许调整首页分组标题与顺序？ | **A**：允许仅改分组标题/顺序与行样式（入口集合/跳转/文案不变），由 lead 确认解除该条冻结； | **B**：分组标题与顺序完全不动，只做组件/样式统一（保守，视觉收益略低但零 IA 争议）。 |
| 2 | `SettingsTeaRoomPage` 是否从 `Form` 迁移到 `HMSettingsGroup` 自绘壳？ | **A**：迁移（S01 P0 根治），并在真机重点回归键盘与 SecureField； | **B**：保留 `Form`，只局部改字体/颜色（深色 grouped 底色分叉仍在，P0 不闭环）。 |
| 3 | `ProvidersView` / `SessionManagementContent` 是否纳入本轮？ | **A**：仅边缘对齐（16pt 边距、状态条复用），结构与异步逻辑不动，排批次 4； | **B**：完全不动，留后续独立任务（首页/详情页间仍有 4pt vs 16pt 边距差）。 |
| 4 | 是否引入 OpenCode 式彩色图标底板（`SettingsRows.swift:105-117`）？ | **A**：不引入，保持 HM 单色灰阶 + 语义色（符合 `Theme.swift:6-8` 与冻结 token）； | **B**：局部彩色底板，视觉更接近系统设置，但改变已冻结设计语言，需 lead 明确批准。 |
| 5 | 成功提示是否增加自动消失？ | **A**：不增加，本轮仅统一单槽位与样式，保持零行为变化； | **B**：统一 4s 自动消失（属交互行为变化，违反「功能不动」口径，不建议本轮）。 |
| 6 | 首页 `notificationSummary`（「已开启」）与通知页 badge（「系统已允许」）词表是否统一？ | **A**：本轮仅记录不修改，进文案 backlog； | **B**：统一词表（涉及文案语义变更，需 lead 确认）。 |
| 7 | 可读最大宽度统一到 720pt 还是 `HMMetrics.readableWidth=760pt`？ | **A**：统一 720pt（与首页/详情 scaffold 现状一致，最小改动）； | **B**：统一 760pt（需同时改首页、scaffold、sheet，收益很小）。 |

### 建议迁移批次（4 批，先低风险后高风险）

1. **批次 1（底座 + 无异步静态页）**：新增 `SettingsUIKit.swift`；`SettingsComponents.swift` 保持兼容；改 `SettingsAppearancePage`、`SettingsReadingPage`、`SettingsImageAttachmentsPage`、`SettingsDiagnosticsPage`、`SettingsDetailScaffold(scrolls:false)` 边距。风险最低，立即统一 60% 行规格。
2. **批次 2（首页 + 有绑定但无键盘页）**：`SettingsView` 换 `HMSettingsHubRow`/`HMSettingsStatusCard` 并按方案 A 重排分组；`SettingsConversationDisplayPage`、`SettingsSendingPage`、`SettingsPermissionPage`、`SettingsNotificationsPage`、`RootProvidersPage` 返回样式。重点回归官方设置回读与通知权限弹窗。
3. **批次 3（高风险输入/异步页）**：`SettingsTeaRoomPage` 去 `Form` 化；`WebSearchSettingsView` 四组化；`TaskNotificationSettingsSheet` 可选对齐。重点回归键盘、SecureField、5 个异步保存/测试流程与清除 Key 二次确认。
4. **批次 4（嵌入式边缘对齐，可选）**：`ProvidersView` 行 inset 4→16、`SessionManagementView.noticeBanner` 换 `HMSettingsStatusNotice` + maxWidth 720、`ExtensionsView` 返回样式。只动视觉边缘，不触碰 swipeActions / sheet / 加载状态机。
