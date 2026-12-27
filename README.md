# Harness Mobile

仅自用的 iOS App：在 iPhone 本机运行 **官方 DeepSeek Harness（DSH）`web` profile**，SwiftUI 原生客户端直接调用官方 HTTP / WebSocket API；同时通过自实现的 AI Hub 直连（E2EE v2）远程连接自己的电脑。本机上与远程使用**同一套聊天 UI**，差异由统一状态协议与能力位（`capabilities`）表达。

> 唯一详细交接文档是工作区根目录本地 `HANDOFF.md`（gitignored，不提交）：包含当前构建/提交/CI 状态、固定团队与协作铁律、环境命令（推送 443 wrapper、CI annotations 查询）、完整架构、远程协议事实、已知限制、下一步路线和常见坑。新会话先读它。

## 当前状态（2026-12-27 下午）

- **最新版本：build 77（已推送；CI #77 / 真机待验收）**。根据 build 76 真机反馈（root/session 滑动卡顿、文件夹折叠、长按卡片、归档散乱、搜索/键盘/底部按钮）修正：
  - **滑动/键盘**：`HMHalfDrawerContainer` 改用持久 `progress` 单源；拖动 1:1 无动画；提交与回落都从当前位置走同一条 release spring，不再出现 `@GestureState` 归零硬弹；仅提交翻转时播一次 `.snap`，回落/取消不震；手势取消安全回位；抽屉打开或拖动时忽略键盘底部安全区，搜索键盘不顶起页面，抽屉关闭时聊天输入区仍正常避让键盘。
  - **搜索/筛选玻璃控件**：根页「工作区」行右侧两枚 44×44 原生交互玻璃圆（20pt `magnifyingglass` / `slider.horizontal.3`，间距 8）；搜索圆用 `GlassEffectContainer` + `glassEffectID` + `.matchedGeometry` 展开为玻璃搜索胶囊（无 placeholder、自动聚焦），右侧独立 44×44 玻璃 `xmark` 取消圆；展开时「工作区」文字与滑杆隐藏；搜索聚焦时底部按钮淡出；取消恢复。滑杆玻璃圆放在 Menu label 内（`.menuStyle(.button)`），三态筛选绑定不变。
  - **底部按钮**：改回两枚独立 50×50 原生交互玻璃圆形图标按钮：`puzzlepiece.extension.fill` 扩展、`gearshape.fill` 设置，无可见文字、仅无障碍标签。
  - **归档回原工作区**：撤回单独「已归档」文件夹/玻璃「恢复」按钮；本机与远程归档行都留在所属工作区原位（灰色、无状态点、不可打开、不参与置顶），只有不被任何工作区 `sessionIds` 归属的才进「未分组」；远程通过 `/workspaces` 的 `sessionIds` 合并分组；`隐藏 / 全部对话（显示已归档）/ 仅显示已归档` 共用同一分组与行组件。
  - **长按菜单**：归档/取消归档只在长按；本机活跃行保留原 8 项、归档行取消归档 + 复制 ID；远程归档行取消归档（真实 `restoreArchivedSession`）+ 复制 ID，远程活跃行只读：复制会话 ID + 刷新远程会话；不伪造远程写动作。
  - **文件夹折叠**：远程所有工作区组 + 未分组、本机「其他会话」组补齐折叠箭头/计数/本地持久化（远程按 profile 隔离）；「已置顶」组不加箭头。
  - 仍保留顶部融合胶囊 88×44、字号比例、本机/远程会话页 44×44 返回圆与 22pt 间距、扩展/设置左侧返回；标签、通知、置顶项目、会话信息 Sheet、远程写菜单/请求留到下一批（远程写协议已只读核对，端点/权限/幂等事实见 HANDOFF）。Windows 无 Swift 编译；`check.py`/两套回放/diff 检查通过，CI #77/真机待验收。
  - 旧 build 76 = 修 build 75 CI 唯一编译错：`HMRootContent.swift:409/414/419` 文件级 `remoteArchivedNotices` 访问 `@MainActor` 的 `RemoteConnectionState` 属性，补 `@MainActor`；行为不变。本轮按 OpenCode Mobile 与 DSH 桌面客户端源码重做抽屉根页与会话头部：
  - **抽屉全屏 + 层级/跟手动画**：抽屉根页铺满物理全屏，固定在下层并随进度 0.96→1 缩放；会话卡片在上层，打开时右移一个抽屉宽度（0...`drawerWidth`，露出右侧 25% 会话卡片，带屏幕圆角与 `DrawerScrim` 变暗）；拖动 1:1 跟手、过半或朝目标轻扫提交、临界阻尼释放弹簧；提交时播 `.snap`（soft impact 0.7）；顶部按钮/scrim/选会话等路径统一弹簧动画；Reduce Motion 不滑动但保留触感；关闭静止卡片圆角归 0、盖满全屏。全屏容器 `.ignoresSafeArea(.container)` 保留键盘安全区，四边安全区只给内容层恢复一次。
  - **根页字号/比例（用户确认）**：`Harness Mobile` 22 semibold；数据源行 17（选中 semibold primary，未选 86% primary，Increase Contrast 100%）；「工作区」17 semibold secondary；文件夹分组/图标 14 semibold secondary + 计数 12 tertiary；会话行 17（空闲 86% primary regular、运行/等待 medium primary、选中 semibold primary、归档 tertiary）；搜索字段 17、高 44；搜索/滑杆/顶部胶囊/底部操作统一 20pt 图标、44/50pt 热区；底部 `[扩展]` 17 semibold 胶囊 + 设置 50pt 圆。
  - **顶部与会话页对齐**：根页右上原生融合胶囊 88×44（`folder.badge.plus` 新建工作区 / `+` 配对电脑，`GlassEffectContainer` + `glassEffectUnion`，无手绘分割线/自绘胶囊）；本机与远程会话页返回根页按钮均为 44×44 原生玻璃圆，中心 `safeTop+30`，左缘 `W+12`，与抽屉胶囊（右缘 `W-10`）同水平线、打开态间隙 22pt 不遮挡（远程根路径改自定义 header，旧调用保留原生 toolbar）。
  - **三态归档筛选（跟 DSH 桌面源码）**：去掉常驻「工作区/已归档」胶囊；「工作区」行 + 纯图标搜索/滑杆，滑杆原生 Menu：「隐藏已归档（默认）/ 全部对话（显示已归档）/ 仅显示已归档」，本地持久化偏好；搜索仅作用于当前筛选范围。本机活跃行保留原 8 项长按动作，归档/取消归档只在原生长按菜单；运行中归档先弹「停止并归档此会话？」并以 `stopActivity: true` 执行；归档行灰显、不可打开、无状态指示，只给取消归档 + 复制 ID。远程活跃行只读；归档行在筛选下展示真实「恢复」按钮，`showAll` 底部独立「已归档」组。运行中显示 18pt 旋转开口环（Reduce Motion 静态环）、等待审批/提问保留橙点；未读蓝点仍未接真实数据，不造假。
  - **其他**：扩展/设置全屏页改自身导航栈左侧系统「返回」；搜索展开为整行搜索框 + 独立取消，不再挤压换行；本地重复引擎状态行与工作区筛选 chips 已移除；回收站仍只走设置→存储与会话；远程写动作/搜索、真实未读/已读、转录磁盘缓存均未接。
  - Windows 本地无 Swift 编译；`check.py`/两套规则回放/`git diff --check`/staged 敏感扫描通过；CI #75 与真机验收待结果（重点：抽屉层级/动画/触感、安全区与键盘、搜索/筛选、长按归档与取消归档、远程恢复、字号观感、性能）。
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
- **仍缺（后续）**：远程审批/提问交互、图片/文件附件上传与画廊、远程模型/权限/团队切换、目标/待办/统计、队列/插话未接；远程侧栏长按动作（新建/置顶/重命名/分叉/归档等）待下一批接前端端点与权限门控，远程无单会话回收站/彻底删除端点；斜杠命令只提示不显示输出；旧 `RemoteHistoryView/Store` 暂留回退。build 59 的远程过程实时帧、按需详情与文件下载/QuickLook 尚待真机验证。
- 未提交的 ESM 模拟器 WIP（`nodejs-project/patches/plugins/ios-runtime/{node-cli,node-worker-harness}.mjs`、`nodejs-project/tests/node-esm.test.mjs`）**永久不推**，不要混入任何提交。

## 最近版本

| build | 提交 | 内容 | 状态 |
|---|---|---|---|
| 77 | 本次提交 | build 76 真机反馈修复：滑动持久 progress/回落弹簧/单次 snap、键盘不顶页面、玻璃搜索 morph+无 placeholder+玻璃滑杆、底部两枚 50pt 图标圆、归档回原工作区+远端按 workspaces 分组、长按归档/取消归档与远程只读菜单、文件夹折叠箭头 | 已推送；CI #77/真机待验收 |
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
├── HarnessMobile/                           SwiftUI 前端（77 个 Swift 文件；build 67 新增 SessionDrawer，详见 HANDOFF §4）
│   ├── SessionDrawer/                       安静会话行/动作模型/缓存/overlay 组件；本机根页复用其行与动作，overlay 保留但当前不挂载
│   ├── ContentView.swift                    四 Tab 真实根页：本机工作区/会话列表、远程档案管理、扩展、设置；本机工作区入口与动作完整保留
│   ├── ChatView.swift                       统一泛型 ChatView<Store: ConversationStoreProtocol>（本机与远程共用）+ ActivityBlock 等
│   ├── ChatStore.swift                      ConversationStore：本机 DSH 官方 API 状态机（流式/分页/审批/模型/供应商/草稿/统计…）
│   ├── ConversationStoreProtocol.swift      统一聊天状态协议 @MainActor ObservableObject（含 build 57 翻页/富行差异项）
│   ├── AgentBackend.swift                   BackendKind / AgentCapabilities（localDSH、aiHubReadOnly、aiHubWritable）/ AgentBackend 协议 / LocalDSHBackend
│   ├── RemoteConversationStore.swift        远程统一 store（读取/富行历史/显式单页/乐观发送/停止/SSE/重连/resync/共享草稿/403 降级）+ RemoteChatView 包装
│   ├── RemoteChatDraftStore.swift           远程会话共享草稿（App 根持有、仅内存、profile+session 隔离）
│   ├── RemoteHistoryPagingViews.swift       远程顶部更早历史状态栏 + iOS18 下拉松手单页触发器
│   ├── ConversationUIModel.swift / ConversationRows.swift   协议无关统一行模型与共享视图组件
│   ├── LocalChatUIMapper.swift / RemoteHistoryUIMapper.swift  本机/旧只读远程行 → 统一行的映射
│   ├── ChatTimelineWindow.swift             时间线窗口/视口/滚动跟随/顶部加载触发器（Fish Pocket 参考重写）
│   ├── ChatHeaderPanels.swift / ModelPanelView.swift / CommandPaletteView.swift / StatsOverlayView.swift / ComposerAttachmentSheet.swift / HMPresetDisplay.swift / PermissionPickerView.swift
│   ├── ImagePreviewView.swift / ImageAttachment.swift / RecentScreenshotCoordinator.swift / CameraPicker.swift / HMDocumentPicker.swift
│   ├── AIHubCrypto.swift                    AI Hub v2 E2EE：HKDF、AES-256-GCM、AAD（down/sse/params）、canonical/HMAC、upBody
│   ├── AIHubDirectClient.swift              AI Hub 直连：pair、v2 请求/响应/错误（含 400 加密错误解密）、只读会话/消息/connection-info、sendMessage/stopSession/getDelivery/sessionStream
│   ├── AIHubSessionStream.swift             /session/stream SSE 逐帧客户端：URLSessionDataDelegate、data 帧 frameSeq、v2 解密、取消清理
│   ├── AIHubGzip.swift                      纯 Foundation RFC1952 gzip/DEFLATE 解压（z:"g"；当前不协商压缩）
│   ├── AIHubPairingInvite.swift / AIHubQRScannerView.swift  dshpair:// 解析（lan/direct/ipv6/cloudflare/relay 候选）、AVFoundation 扫码
│   ├── RemoteConnectionsView.swift          远程 Tab：档案、配对、详情页（网络线路行/刷新/会话列表/归档恢复）、RemoteNetworkLinesSheet
│   ├── RemoteNetworkLines.swift             RemoteNetworkLineKind / 延迟探测状态 / 自动|手动模式
│   ├── RemoteHistoryModels.swift            远程历史解析/合并/折叠展示模型（旧只读页与 RemoteHistoryStore 仍用）
│   ├── RemoteHistoryStore.swift / RemoteHistoryView.swift / RemoteHistoryRowViews.swift   旧只读实现（保留回退，新入口已不走）
│   ├── ProvidersView.swift / SettingsView.swift / SettingsDetailPages.swift / SettingsComponents.swift / SettingsTeaRoomPage.swift / AppSettings.swift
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
├── tools/dev_checks/check.py                本地静态审查（非编译器；跑完删 __pycache__）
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

- 推送前：逐行审 diff → `check.py` PASS → `git diff --check` → secret scan 0 → `git add -- <明确文件>`（绝不带入 ESM WIP）→ commit → SSH 443 推送（见 `HANDOFF.md` §3）→ `ls-remote` 核对远端 SHA → `git update-ref refs/remotes/origin/main <sha>`。**只有用户明确说“推送”才 commit/push；一次授权一次。**
- 本机引擎运行数据在 App 沙盒 `Application Support/harness-mobile/`：`node-host.json`（含一次性 launch token，勿外传）、`engine.log`、`home/.dsh/`、`workspace/`、`workspaces/<uuid>/`、`tmp/` 等。

## 架构要点

- **本机**：`NodeHost` 后台启动 `nodejs-project/main.mjs` → 官方 DSH web profile（launchUrl 认证）→ `WebEngineClient` 走 `POST /api/<method>` 与 `/api/remote.mux` WebSocket；`ConversationStore` 驱动 `ChatView`。
- **统一聊天**：`ChatView<Store: ConversationStoreProtocol>` 只认协议（状态只读属性 + 草稿/发送/停止/审批/模型/预设/团队/目标/分页/新建工作区及 build 57 翻页/富行差异项）；本机 `ConversationStore` 扩展遵循；远程 `RemoteConversationStore` 实现同一协议。视图差异用 `AgentCapabilities`：`.localDSH` 全开；`.aiHubWritable`（M2a：仅 canSend/canStop）与 `.aiHubReadOnly`。`ContentView.ChatDetailView`、工作台/设置/侧栏/会话管理仍用具体本机 `ConversationStore`。
- **远程连接**：`RemoteConnectionsView` 管理档案（UserDefaults 非敏感信息 + Keychain 凭据）；线路只来自电脑下发（配对二维码 + `/connection-info`）：lan/direct/ipv6/自建 relay/Cloudflare；自动模式直连优先、不可达走 relay/Cloudflare、直连恢复切回（25ms 防抖）；手动模式固定；**不做**第三方厂商线路、手机手填中转、裸 TCP、Tailcat/P2P。
- **远程会话（M2a + build 57）**：`RemoteChatView` → `RemoteConversationStore`：`RemoteHistoryStore` 首屏取 `limit=50&thin=1` 权威页；更早历史由用户顶部下拉松手/按钮显式一次一页（`limit=50`，独立 `nextOlderBeforeSeq`，仅严格前进的 `page.oldestSeq` 推进，server `hasMore=false` 才到头；空页/无可见新增不等于到头；游标停滞报可重试错误）；翻页不改 `streamCursor/lastSeq`。SSE `/session/stream` 实时流（`AIHubSessionStream` 逐帧解 v2 AES-GCM，`AIHubE2EE.sseAAD`，frameSeq 每连接每条 data 帧从 1 递增，重连重新从 1；当前不协商 gzip）；发送 `POST /session/send`（文本、幂等 `clientMessageId`、无 mode）；不确定结果 `GET /session/delivery` 核对；停止 `POST /session/stop`（等 `turn/end`）；403 降级只读并恢复草稿；断线退避重连；普通 `session/resync-required` 回退权威快照，`final:true` 只重连不重建。历史项全部进入统一时间线：纯正文走原 MessageBubble，工具调用/思考步骤/只读图片/未知块走共享富行，结构化行（压缩/重试/命令/唤醒/问答/turn 错误/中止/超限/未知/workflow 兜底）可见。SSE 实时工具活动、审批/提问、附件/画廊、模型/权限/团队/目标/统计、队列插话仍未接（工具/审批等事件只推进 seq 游标）。
- **协议事实**：详见 `HANDOFF.md` §5 与 `nodejs-project/tests/aihub-remote-contract.md`（以 HANDOFF 的最新核对结论为准：SSE 明文是裸事件、无 `session/event` 外壳；心跳加密帧也占 frameSeq；send/stop 需 `input` 仅 full 档；400 业务错误是 v2 加密信封；`/session/messages` 为权威快照）。
- **本机执行层**：`nodejs-project/patches/plugins/ios-runtime/` 自研 bash/沙箱/网络策略/只读 curl/茶话间 FileBrowser/离线 git/sqlite3(rg 等)，默认拒绝网络，显式授权策略；真机已验证多项（见 HANDOFF §8）。
- **搜索**：手机内置 `dsh-web-search-free@1.11.1`，五引擎优先级 tinyfish → keenable → anysearch → baidu → searxng；密钥只存本机 DSH profile 插件配置，不进仓库/日志。

## 命名

| 项 | 值 |
|---|---|
| 显示名 | Harness Mobile |
| Target / Scheme | HarnessMobile |
| Bundle ID | com.lemon1203.harnessmobile |
| URL Scheme | harnessmobile |
| 版本 | MARKETING_VERSION `1.0.0`；CURRENT_PROJECT_VERSION 以 `project.yml` 为准（当前 build 69 候选，恢复真实根页与工作区能力、删除占位首页，待 CI/真机复验） |

## 产品定位与固定分工（长期约束）

- **纯自用、不上架、不分发**；长期项目，按完整里程碑交付，不把半成品丢给用户一轮轮试。
- **一套聊天 UI 同时服务本机与远程**：最终只有统一状态协议 + 泛型 `ChatView`，差异封装在 backend 与 `capabilities`；不维护两套聊天界面。旧的 `RemoteHistoryView/Store` 仅作过渡回退。
- **远程只连自己的电脑与自定义网络**：局域网/手填直连/IPv6/自建 relay/Cloudflare；电脑端只跑官方 DSH Desktop + `dsh-mobile-plugin`；不用第三方中转、不做第三方厂商线路。
- **固定团队**：`lead`（产品经理/技术负责人：需求范围、架构与参考选择、派活、审 diff、集成、版本号、推送、文档；不越权写业务代码）+ `frontend-ios`（唯一前端，`HarnessMobile/**`）+ `backend-ios`（唯一后端，`nodejs-project/**`）。禁止新建/唤醒其它队友；429 时给原席位续做，不加人。
- **协作方式**：用户提需求/优先级/真机现象；lead 先讨论方案再派活，每批说明“改什么、怎么验、怎么反馈”；**只修 bug 也要推进主线**；**攒完整批次再推**，用户明确“推送”才 commit/push（一次授权一次）；不修改用户的模型/路由/profile 配置。
- **参考先行**：DSH 官方实装源码是协议、过程/工具/重试语义的唯一标准；OpenCode Mobile 官方手机端是整体手机体验第一参考；LobsterAI 补产物/权限/异步状态，Happy 补 E2EE relay/通知/模型+effort，Clawket 只学管理台思路且不复制 AGPL 代码，ColliePWA 补待处理/快捷回复，Fish Pocket 仅补 iOS 原生细节；Apple HIG 用于原生与无障碍。`docs/ui-baseline.md` 是 build 35 历史冻结稿，M2 以 HANDOFF §R/§7 与最新用户决策为准。
- **证据分级**：严格区分【真机确认】【本地验证】【待验证/推断】；`check.py` 通过≠编译/真机通过。更多细节（完整构建历史、协议、坑、下一步）见本地 `HANDOFF.md`。
