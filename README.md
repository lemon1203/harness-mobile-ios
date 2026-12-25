# Harness Mobile

仅自用的 iOS App：在 iPhone 本机运行 **官方 DeepSeek Harness（DSH）`web` profile**，SwiftUI 原生客户端直接调用官方 HTTP / WebSocket API；模型通过官方 DeepSeek 路由及可手动添加的模型提供商接入。长期还要实现自研协议「远程电脑」连接。

> 唯一现行开发交接文档是工作区根目录的本地 `HANDOFF.md`（不随仓库提交）：写有当前状态、三人分工、开发原则、验证证据、参考来源、下一步。本 README 只保留简介、目录与构建入口。

## 当前基线（2026-12-25）

- 历史已推送并真机确认：**build 22**（`e9f6a84`）删除功能与 bash M1；**build 23**（`22ccfdb`）glob/grep rg、`uname`/`id`、M2a `node` 真 Worker；**build 24**（`001b836`）真机确认 M2b 核心（`sync_rpc=available child_process=sync+async`、Worker cwd/相对 fs、execSync/spawnSync/async/timeout、嵌套 depth 2、glob/grep/rg）及非临时越界写/真 symlink 写穿 EROFS；**build 25**（`992d1c2`）真机确认 `$TMPDIR`/symlink/硬链接清理修复（A1–A5）与只读 git PoC（`git --version/status/log/diff/show/branch/rev-parse`、写/网络命令拒绝、只读不改仓库，B1–B3）。
- **build 26（`fe569d5`，已被 build 27 取代）**：含滚动静止/胶囊/左滑返回修复、触感 generator 预热；其 just-bash 内置 sql.js `sqlite3` 真机不可用（`globalThis.Function constructor is blocked`），文件型建库触发 worker 清理关闭受保护 fd 导致 App `EXC_GUARD/GUARD_TYPE_FD`，勿在 build26 使用 `sqlite3`。
- **build 27（`e7c6b95`，真机确认通过）**：`sqlite3` 改用 Node 24 内置 `node:sqlite` 实现离线 CLI（限制 DB 到 workspace/tmp 可写根，拒绝 `ATTACH DATABASE`/`VACUUM INTO`/`load_extension`/危险 PRAGMA/点命令，支持 `-version`/`:memory:`/文件库读写/`-csv/-json/-header/-separator/-readonly/-bail`/stdin）；两处 `new Worker` 增加 `trackUnmanagedFds:false` 修复 build26 的 worker fd `EXC_GUARD` 崩溃；相册上限 4→20、新增拍照/文件导入（旧 SwiftUI `fileImporter` 在 iOS27 有确认回调丢失 bug，由 build28 替换）、最新截屏缩略图快捷添加、会话级图片画廊（`1 / N`、左右滑、双指/双击缩放、下滑关闭）、文字+图片同气泡与多图折叠展开、切后台回前台空白修复、跨 Markdown 块选区复制、`+` 菜单重排；新增相机/相册读取权限说明。真机自检：sqlite3 内存/持久化/更新/外部路径拒绝/ATTACH拒绝/点命令拒绝/5次稳定全 PASS；node worker 无新增 fd 警告/无重启/无 EXC_GUARD；`child_process.execSync('sqlite3 -version')` 正常。
- **build 28（`a03a637`，用户真机验收通过）**：① UI 整体重构（主参考 Fish Pocket 的黑白灰/留白/浅灰气泡/系统分组设计原则 + Apple HIG，不复制代码素材、不参考 AI-Hub）：Theme tokens 改中性单色与系统语义文字色/独立高对比 `brand/brandOn`，侧栏改原生 Large Title + 轻量新建入口 + inset grouped 会话列表，设置中心与二级页改原生导航标题/系统分组列表，聊天头/ActivityBlock/错误条/回底胶囊/composer/统计条/空态同步轻量化，星星滑条与品牌标识对比度 QA；完整保留功能行为；② 文件选择器修复：移除 SwiftUI `.fileImporter` 同链竞态，改 UIKit `UIDocumentPickerViewController(asCopy:true, allowsMultipleSelection:true)` + 明确 delegate 回调、dismiss 附件 sheet、主线程预规划目标/后台复制到工作区 `uploads/`、主线程回填草稿或显示中文失败原因（新增 `HMDocumentPicker.swift`；`tools/dev_checks/check.py` 白名单加 `UniformTypeIdentifiers`）；③ 系统相机/相册中文化：新增 `HarnessMobile/zh-Hans.lproj/InfoPlist.strings`，`project.yml` 增 `CFBundleDevelopmentRegion: zh-Hans`、`CFBundleLocalizations: [zh-Hans, en]`；④ 远程复用底座 Phase 1：`WebEngine.swift` 新增 `@MainActor protocol ChatTransport`（完整无默认参数 requirement + extension convenience overloads，`WebEngineClient: ChatTransport`），`ChatStore` 通过 `ChatTransport?` 注入，`configure(transport:)` 新增、`configure(launchURL:)` 行为不变；`supportsSessionDelete=false` 时按既有 plugin-unavailable 降级；仅抽象、不含远程连接实现。`check.py` PASS（35 Swift）；未编译未真机；注意 build27 的旧 `fileImporter` bug 在 build28 修复。
- **build 29（`1ebce74`，已推送；git 写能力真机确认通过，UI 进入 build30 改版）**：① Fish Pocket 第二轮定向 UI 改版（task-41，只改展示层，不复制源码/图标/素材/提示词，不参考 AI-Hub）：tokens 精确对齐 Fish 设计文档 §3（纯白 `#FFFFFF`/深 `#0C0C0D` 画布，field `#F3F3F4/#1A1A1C`，grouped `#F5F5F6/#141416`，用户气泡/搜索/选中 `#ECECEE/#222225`，control `#E5E5E8/#2A2A2E`，stroke `#E3E3E6/#2E2E32`，主文字 `#0C0C0D/#F2F2F3`，次文字 `#6B6B72/#9A9AA0`，弱 `#A3A3AA/#6E6E74`，运行绿 `#12A06A/#3DD68C`，等待橙 `#D98A00/#F5A524`）；分组圆角22/输入框28/用户气泡22，去卡片描边阴影；新会话空态改极简44pt「Harness」字标+“今天想做点什么？”+轻胶囊工作区/预设/模式+横滑建议任务；composer 主行只留38pt描边+圆钮、16pt输入、38pt黑色发送圆钮，模型/权限/忙碌发送退为输入区上方无底色文字行；用户气泡纯浅灰平色圆角22/16pt，助手正文16pt直接铺开；ActivityBlock 去白卡改一行灰字可展开，ChangedFilesCard 轻行“改动了N个文件 +a −b”；侧栏改44pt轻列表（当前行浅灰、运行绿点/等待橙点、13pt分组标题），搜索42pt浅灰胶囊+轻新建行+底部回收/设置与引擎状态；设置加引擎状态卡、22pt浅灰分组、行高50、9入口全保留；Providers/Remote/Workbench/Stats随tokens统一。行为零回归。② git 写能力 Phase 1（task-42，本地离线安全写，`nodejs-project/patches/plugins/ios-runtime/git-tools.mjs`）：新增支持 `init [-b <branch>] [<dir>]`、`add [-A|-u] <pathspec>`、`commit -m`/`-a`、`config [--local] user.name|user.email`、`branch <name>` 创建/`-d|-D` 删除、`checkout -b|现有分支`、`switch -c|现有分支`；保留只读 status/log/diff/show/branch/rev-parse；写命令限定 repo 与路径 canonical 位于 `iosWritableRoots`（workspace/tmp），拒绝 `-C` 外部、外部 repo/init、符号链接/junction 逃逸、外部路径 add；commit 仅读 repo-local config 身份（缺失给中文可操作错误），不读宿主全局 config/凭据；脏工作区切分支/删当前分支拒绝；网络 `clone/fetch/pull/push/ls-remote/remote` 与未支持写/merge/reset/tag/stash 等明确拒绝；无新增依赖；本地 60 项 git-write 测试 PASS + 真实 git 2.56.1 交叉校验 + 只读回归 29/29、M1 47/47、links31/31、hardlink6/6、provider20/20、sqlite26/26；lead 独立 smoke 通过（init/config/add/commit/status/log/branch/checkout/switch，真实 git 可读；外部 init/pull 拒绝）。`check.py` PASS（35 Swift）；未编译未真机。
- **build 30（`4041f7e`，CI 编译失败，已被 build 31 取代）**：① 全站统一原生 Liquid Glass（task-43，只改展示层，保留 task-21~42 行为）：删除实底开关/`HMSolidTabBar`/`HMTabBarNativeVisibility` 等整套实底分支，始终原生 TabView 系统 Tab（聊天详情隐藏 Tab、左滑返回保留）；新增 `HMGlassChromeButton` 直接对真正的 `Button` 应用 `.buttonStyle(.glass)`（iOS 26+，旧系统 `.borderless`，不写死 frame，由系统决定尺寸/热区/间距），`HMGlassContainerModifier(cornerRadius:)` 用 `.glassEffect(.regular, in: RoundedRectangle(...))`；Providers 添加/编辑/选择模型、PermissionPicker、附件「添加内容」、回收站/归档、工作台/文件预览、模型面板、命令面板、Stats、新建工作区、Remote、HMSolidActionSheet、删除确认、ApprovalSheet 等统一原生 `NavigationStack` toolbar 或系统 Glass 按钮：关闭/取消 `×`、保存/完成/确认 `✓`、刷新 `↻`，仅系统 confirmationDialog 保留文字取消；chatHeader 返回/工作台用 `HMGlassChromeButton`，composer 单行 28pt 玻璃输入块（`+`、发送/停止用系统 Glass 按钮），模型/权限/busyEnter 从输入框常驻行移除、收进附件 sheet `modesCard`（chat 模式仍隐藏 Agent 权限；危险权限二次确认保留），`pendingBusyStrip`/错误状态行保留；ImagePreview 单图/画廊右上角 `×`/分享/保存改玻璃图标按钮；② 网络能力 Phase 1（task-44）：新增 `network-policy.mjs`（默认拒绝网络，显式 policy 文件：`enabled`、精确/`.suffix` allowedHosts、默认 HTTPS-only、默认拒 loopback/private/元数据 SSRF、重定向默认 0/上限3、timeout 默认10s/上限60s、maxResponseBytes 默认1MB/上限8MB）与 `curl-tools.mjs`（仅授权后 GET/HEAD；拒绝 POST/PUT/DELETE、`-H/-d/-o/-u/-k/--proxy` 等；响应有界/超时/重定向逐跳重验，不写文件、不打印凭据）；`shell.mjs` 注册 `curl`，just-bash 内置 curl 仍未启用；git `clone/fetch/pull/push` 仍拒绝；③ 茶话间（task-45/46，专用于局域网 FileBrowser）：设置新增「连接 → 茶话间」，URL 默认 `http://192.168.123.2:8080`、用户名默认 `agent`、密码 `SecureField` 只存 Keychain（留空保留旧密码）；启用保存时以 0600 原子写 `Application Support/harness-mobile/tea-room.json` 与 `network-policy.json`（仅允许该 host、allowPrivate/allowHttp 按 URL scheme、allowMetadata false、maxRedirects 0、timeout 15000、maxResponseBytes 4MB），停用/清除只删这两文件并保留 Keychain 密码；新增 `tea-room-tools.mjs` + shell 注册 `tea-room` 命令：`status`、`list [dir] [--json]`、`read <path>`、`write <path> [--text ...]`（或 stdin）、`append <path> [--text ...]`、`mkdir <path>`；读 `tea-room.json`、强制经 `network-policy` 的 `authorizeUrl`、FileBrowser API `POST /api/login`→JWT 仅内存、`X-Auth`、`/api/resources`/`/api/raw`/`POST ?override=true`；相对路径严格校验拒绝绝对路径/`..`/`.`/反斜杠/NUL；响应有界、超时、不跟随重定向、不打印密码/token；`project.yml` + `zh-Hans.lproj/InfoPlist.strings` 增 `NSLocalNetworkUsageDescription`。本地验证：`tea-room` mock 测试、`curl`/网络门 28/28、M1/git/sqlite/provider 等回归通过；lead 在 Windows 用 `tea-room-tools.mjs` 实连路由器 FileBrowser 实测 `status/list/read/write/append/stdin/路径逃逸拒绝/策略关闭 exit77` 全部通过（临时测试文件已清理）。④ 模型供应商 API Key 本机记忆（task-47）：`KeychainStore` 按 `provider-key.<keyRef>` 保存 Key（AfterFirstUnlockThisDeviceOnly，不进 UserDefaults/日志）；编辑已有供应商时自动从 Keychain 预填并用 SecureField 圆点遮挡，新增眼睛按钮临时显示/隐藏；已保存 Key 可直接重新「获取模型」/调整模型，无需重填；升级前未在本机保存的旧 provider 提示重填一次后自动记住（留空保存保持服务端原 Key 不变）；保存成功后才写 Keychain。风险/待真机：`.buttonStyle(.glass)`/`.glassEffect` 需 CI 编译确认；iOS NodeMobile 对局域网 HTTP 的 fetch/本地网络权限弹窗需真机确认；FileBrowser 项目已归档无安全更新，仅内网使用。`check.py` PASS（36 Swift）；未编译未真机。
- **build 31（`a2511bf`，CI 编译失败，已被 build 32 取代）**：修复 build30 CI 编译失败（`ChatView.swift` 被上一轮编辑误插入重复代码块/缺少或多余大括号，导致 45 个 `Attribute 'private' can only be used in a non-local scope` 错误）：移除重复的 `floatingPanelBottomPadding`/`messagesArea`/损坏的 `emptyState` 片段，恢复单一 `emptyState`、正确闭合 `.sheet`/`composer`/`stopButton`/`ChatView` 作用域；保留 task-43 的全部 ChatView 设计改动（`+`/发送/停止真实按钮、composer 单行玻璃容器、`onOpenModel`/`onOpenPermission` 托盘入口、停止按钮等），其余 Swift 文件未动。`check.py` PASS（36 Swift），无 Xcode 本地无法编译，已从 GitHub Actions build30 的 Xcode 日志确认全部错误来自 `ChatView.swift` 结构；build31 重新触发 CI。
- **build 32（`09ba27a`，CI 通过、用户真机安装并用于茶话间）**：修复 build31 唯一编译错误 `SettingsDetailPages.swift:59:17: cannot find 'glassGroup' in scope`（task-43 删除实底开关时移除了 `glassGroup` 属性，但 `SettingsAppearancePage.body` 仍残留调用）；删除该调用并同步“外观（仅主题）”注释。build31 完整 Xcode 日志仅此 1 个 error，`HMGlassChromeButton`（`.buttonStyle(.glass)`）、`HMGlassContainerModifier`（`.glassEffect`）及其它 Swift 均已编译通过；本次仅 `SettingsDetailPages.swift` 1 file +1/-2。`check.py` PASS（36 Swift）；未编译未真机，build32 重新触发 CI。
- **当前批次 build 41（已推送，CI/真机待验证）**：修复 build40 CI 编译失败（GitHub Actions run `51799563019`，job `160139358149`，Build unsigned device app exit 65）。build40 共享新增代码仅 3 个 Swift 错误：① `HarnessMobile/WebSearchSettingsView.swift:119/123` `cannot find 'selectionBinding' in scope`（`providerOptionsContent` 参数名为 `selection: Binding<String?>`，函数体误写 `selectionBinding`；改回 `selection.wrappedValue` 读/写）；② `HarnessMobile/ChatStore.swift:2517` `type 'ChatStore.WebSearchSettings' does not conform to protocol 'Equatable'`（stored `JSONObject=[String:Any]` 无法合成等号；为该 struct 手写 `static func ==` 比较语义字段 `pluginAvailable/searchProvider/fetchProvider/searxngURLs/hasTinyFishKey/providerOrder/enableFetch`）。同时升 `project.yml` 到 41；未改其它功能/前端布局/后端文件；ESM WIP 仍未纳入。本地 `check.py` PASS（44 Swift、4 YAML）、`git diff --check` 通过；**未编译未真机，build41 CI/真机待确认**。
- **build 40（`776e220`，已推送；CI 编译失败，由 build 41 修复）**：①远程侧栏工作区分组：`AIHubDirectClient.listWorkspaces` 调用官方 `/workspaces`，`RemoteConnectionState` 顺序读取 sessions + workspaces（workspaces 失败降级未分组、sessions 失败保持原错误），`RemoteWorkspaceGroup` 按工作区顺序/成员原序/去重/首命中/省略空工作区/余项 `__ungrouped__` 末尾，`RemoteConnectionDetailView` 使用可折叠分组 Section（折叠状态按电脑 profile 持久化）；保留上次在线状态；网络错误按 URLError（-1009 等）给可操作中文指引并区分 LiveContainer 权限；候选标签区分局域网/私网 IPv6/mDNS/TryCloudflare/公网；`NSLocalNetworkUsageDescription` 补 AI Hub 直连用途。②冷启动不自动新建/复用空白会话：`ChatStore.setUp` 只准备默认工作区和加载会话列表，不调用 createOrReuseBlankSession/applyModel/openFollow/cleanup；`refreshAfterProviderChange` 无会话时只刷新目录不建会话；显式「新会话」/打开已有会话正常。③长会话历史：自动展开/前沿续取改为以真实几何 `isNearHistoryTop` 为准（不再被 followBottom 门控）；阈值 -320pt、单次展开 60 条，顶栏在脱离跟随/靠近顶部时显示剩余条数/加载中/错误+重试（hidden>0 也显示错误），锚点丢失按尾窗恢复；修复“底部进入截断、中间进入正常”。④过程展示：ActivityBlock 仅当对应 assistant 是当前最后一条时显示，避免新一轮思考阶段同时挂在上一轮回复前和末尾；滚动跟随监听整个 `activityItems`（思考文本原地追加/工具状态变化均触发）而非仅 count。⑤模型与供应商：`ProvidersView` 改为原生 List insetGrouped，自定义供应商行 trailing swipe「删除」+ confirmationDialog（名称/模型数/清理 Key/当前会话需重选模型/不可撤销）；`ChatStore.deleteProviderConfig` 用官方 `settings/mutate` ns `llm-pi-ai` `unset path ["providers", id]` + 回读验证 + 未被其他供应商复用的 `credentials/unset` + Keychain 清理 + refreshAfterProviderChange；官方 DeepSeek 不可删除。⑥扩展 Tab 与手机搜索：`MainTabView` 改为 4 Tab「本机 / 远程 / 扩展 / 设置」；新增 `ExtensionsView.swift`、`WebSearchSettingsView.swift`，扩展页第一项「网页搜索与获取」（仅影响手机本机 Agent）：网页搜索可选 DeepSeek 服务端搜索(`deepseek-official`)/DeepSeek Search API(`deepseek-search-api`)/自建(`web-search-free`)，网页获取可选本机直接获取(`http`)/DeepSeek Fetch API(`deepseek-fetch-api`)/自建(`web-search-free`)；自建配置 SearXNG 多实例 URL（可公网 HTTPS+局域网）、TinyFish Key（SecureField，已保存不回显，可清除）、SearXNG/TinyFish 优先级、enableFetch，支持测试与保存；`ChatStore` 经 `settings/describe`/`settings/mutate` ns `web`/`web-search-free` 读写，测试走插件 `/api/web-search-free/test-keys`，并新增 `WebEngine.rawRouteJSONObjectBare` 读取裸 JSON；后端在 `nodejs-project/package.json` 固定依赖 `dsh-web-search-free@1.11.1`，`web-ios.yml` 仅插入 host 入口（不自动接管 web 默认官方、不加载桌面 client 卡片），其他引擎未配 Key 不进入调用链；契约见 `nodejs-project/tests/web-search-free-mobile.md`。⑦验证：`check.py` PASS（44 Swift、4 YAML）、`git diff --check` 通过；前后端 Node 镜像夹具（非 Swift 运行）覆盖历史/折叠分组/Provider 删除/设置 mutation/裸 JSON 测试解析；**未编译未真机**，待 build40 CI/真机验收；ESM 实验 WIP 未纳入。
- **build 39（`aec1cb4`，已推送；用户真机使用并反馈问题，由 build 40 修复/扩展）**：修复 build38 CI 编译失败。build38（`948a5d8`）GitHub Actions run `51766450402`（attempt 2）唯一编译错误：`HarnessMobile/ChatView.swift:781:17: error: the compiler is unable to type-check this expression in reasonable time; try breaking up the expression into distinct sub-expressions`（静态审查与 XcodeGen 均通过）。根因：`messagesArea` 在 ScrollViewReader 的 ScrollView 上串了几十个内联 onPreferenceChange/onReceive/onChange 修饰符和三层闭包，build37/38 又追加三组滚动事件后类型检查超时。修复只改 `HarnessMobile/ChatView.swift`、纯结构拆分不改行为：`messagesArea` 缩为 GeometryReader→ScrollViewReader→`timelineScrollSurface`；消息 VStack 拆为 `timelineScroll`/`timelineMessageStack`/`timelineMessageItem`/`timelineStackLayout`/`timelineStackMeasurement`；原超长 modifier 链按原顺序拆为不透明 some View 小 helper：`timelineScrollBaseModifiers`（coordinateSpace/2 preference/scrollDismisses/overlay/暂停检测）→`timelineLifecycleEvents`（onAppear/task/onDisappear）→`timelineSessionAndDraftEvents`→`timelineMessageIdentityEvents`（last.id/isNear/followBottom/hidden）→`timelineSendingAndStreamEvents`→`timelineProgressEvents`→`timelineFocusAndKeyboardEvents`→`timelineStatsAndSceneEvents`；每段 2–6 个修饰符，所有 guard/延迟数组/回底 async token/键盘可见/scenePhase 后台复位/底部哨兵/尾部留白不变。本地验证：`check.py` PASS（42 Swift、4 YAML）、`git diff --check` 通过、与 HEAD 自动对照修饰符与关键调用计数一致；**本地无 Xcode 未编译，CI/真机待确认**。build38 同时含 build37 两个 UI 回归修复与 M1a/M1b 远程直连配对协议/只读列表代码；build39 只新增 ChatView 结构拆分，故本轮 CI 若通过，安装包即同时含上述全部功能。ESM 实验性补丁仍为本地 WIP，不纳入。
- **build 38（`948a5d8`，已推送；CI 编译失败，由 build 39 修复）**：①修复 build37 用户真机两个严重回归（只改 `ChatView.swift`）：长会话进入不在底部/点回到底部只动一下又回弹——自动展开与前沿续取在 `followBottom` 时被后台预取触发、把跟随关掉并把旧首条锚到顶部；现在 `isNearHistoryTop` 初始 false，所有自动展开/续取 guard `!followBottom`，onChange(isNearHistoryTop) 仅 nearTop && !followBottom，新增 onChange(followBottom) 处理 true→false 时展开，`followBottom` 时顶部 loader 恒为 1pt（后台预取≤80页不改底部布局），`resumeFollow` 先作废旧补滚、异步等尾窗收缩后再动画滚到末尾并多次 settle；并参考开源 Fish Pocket 加独立底部哨兵 `hm-chat-bottom-anchor`（外层 bottom padding 20→2 抵消 spacing 18，保持末尾约21pt留白）。统计条/输入栏下移贴近屏幕底部：ChatView 根 ZStack `.ignoresSafeArea(.container, edges:.bottom)`（不忽略键盘），SessionStatsBar 底部 padding 8，composer bottom 有统计条0 / 无统计条且键盘隐藏12 / 键盘可见6，模型浮层 bottom 162/144/138（另加 goal52/todo50）。②远程 M1a 协议底座：`HarnessMobile/AIHubCrypto.swift`（纯 Swift Foundation+CryptoKit：hex/base64url、HKDF pair/session keys、AES-256-GCM nonce||ct||tag、AAD、canonical/HMAC、upBody；`docs/fixtures/aihub-e2ee-vectors.json` 为上游 MIT 向量，前端独立 Node 夹具 10/10 输出+4/4 解密还原；无联网/Keychain/日志/向量嵌入生产代码）；`AIHubDirectClient.swift`（一次性票据 v2 加密配对、Keychain `AIHubPairedCredentials` 脱敏与存取、E2EE 请求/响应信封、401/403/503/429/时钟偏差/replay 错误处理、`sessions`/`session/messages`/`health` 只读）；`KeychainStore.swift` 追加 `aihub.credential.<profileID>` 方法。③远程 M1b 入口：`AIHubPairingInvite.swift`（解析 `dshpair://v1?data=...`/原始 JSON，只收 HTTP/HTTPS 直连候选：lanUrls→directUrl→ipv6→routes http，错误提示中转/TCP 不支持）；`AIHubQRScannerView.swift`（AVFoundation 扫码，主线程权限回调/专用队列启停/只回传 dshpair://、不打印票据）；重写 `RemoteConnectionsView.swift`（旧档案兼容 + optional base/instanceId/pairedAt；扫码或粘贴配对、候选选择、脱敏确认、配对中禁用/取消不保存/保存失败恢复旧 Keychain/401 重出码/429 重试/网络提示；Keychain 保存成功后写入档案；各档案独立 RemoteConnectionState；只读远程会话列表解析 title/blank/running/updatedAt/lastMessage 预览并过滤 origin=subagent 或 parentSessionId 为 String 的顶层行；loading/离线重试/重配/空态；行不设假点击，只读聊天留 M1c）；`project.yml` 相机用途文案补扫码。④文档：新增 `docs/aihub-direct-architecture.md`（AI Hub 直连+统一聊天架构设计稿；明确 AI Hub App 闭源、仅开源电脑端 dsh-mobile-plugin 做协议参考、UI 行为来自用户截图观察；侧边栏本机/远程电脑划分、子智能体三级抽屉/子会话页/模型随父会话、设置归属、远程 UI 增补清单）。本地验证：`check.py` PASS（42 Swift、4 YAML）、`git diff --check` 通过、新增行凭据扫描 0 命中、前端 Node 镜像算法/状态机夹具通过；**未编译未真机**，build38 CI/真机待用户确认（滚动/统计条布局、扫码权限与线程、Keychain、配对错误映射、只读列表过滤）。ESM 实验性补丁仍为本地 WIP，不纳入本批。
- **build 37（`e4db3b7`，已推送；用户真机发现两个回归，由 build 38 修复）**：UI Baseline v1 收尾与长会话历史修复。① `docs/ui-baseline.md` 固化 UI Baseline v1（一套聊天 UI 服务本机与远程；参考 LobsterAI/HIG/Fish 的交互与状态规则；只允许 bug、计划内增补、无障碍/HIG、新设备形态变更）；② 侧栏底部移除重复「设置」行，仅保留回收站与归档快捷入口；③ 设置「默认权限」压平为二级页直接列选项（保留危险权限二次确认、保存/失败提示）；④ 设置「存储与会话」直接嵌入回收站/归档内容（抽出 `SessionManagementContent` 单一实现，侧栏大 sheet 保留）；⑤ 删除当前会话不再自动新建空白会话（`isReady` 保持引擎就绪，`canSend` 要求有当前会话；由用户显式点「新会话」）；⑥ 标题胶囊高 44pt 对齐两侧 44pt 圆按钮；标题菜单只保留「选择模型」与（非 chat 模式）「Agent 权限」，移除「会话操作…」底部 sheet 与「切换模式」；官方 preset 仅创建/空白会话时可选（`switchPreset` 增加 `messages.isEmpty` 守卫），已有对话中模型/权限仍可切换；⑦ 每条已完成且有文本的助手回复统一显示「复制」，消息内「分叉」移除，会话级分叉保留在侧栏原生 contextMenu；⑧ **长会话历史**：`ChatStore` 记录 follow snapshot 的 `cursor`/`hasMore` 与原始事件，按官方 `session/page` 向更早翻页、去重 prepend 并用稳定 seq→UUID 重建；`ChatView` 保留 30 条本地渲染窗但滚近顶部自动展开、到已加载开头自动续取更早页，顶部显示加载/失败重试，无手动「显示更早」按钮；snapshot 后后台顺序预取（上限 80 页，发送中暂停）；⑨ 附件「添加内容」弹层移除自绘玻璃/透明背景，改为单一原生 sheet；⑩ 统计条按官方三组图标重做：详细 `N 轮 M 步 · X tok/s｜T tok · 缓存命中 P%｜圆环 C%`，简洁仅 `X tok/s｜缓存命中 P%｜圆环 C%`；移除尾部「明细」，点各组打开对应明细；同步修正 `AppSettings`/设置页文案；收紧底部留白；键盘弹出时统计条隐藏不随键盘上移，输入栏仍随系统上移，收起后恢复。**设置归属规则**：`AppSettings`（外观/字号/活动显示/用量详细度/图片质量）是手机本地显示偏好，所有本机与远程会话按手机设置渲染；模型/权限/preset/busyEnter 等执行设置归当前 backend（本机 DSH 或远程电脑 DSH，经 AIHub API），共享 UI 读取并写入当前连接端，不拿本地值冒充远程。本地验证：`check.py` PASS（38 Swift、4 YAML）、`git diff --check` 通过；分页合并算法用 Node 镜像夹具验证（非 Swift 运行）；**未编译未真机**，待 build37 CI/真机验收（历史滚顶自动加载/位置不跳/无重丢、删除当前后空白工作区与显式新会话、设置压平页、标题菜单/复制旧回复、附件单层 sheet、统计条单行三组/点击明细/键盘行为、底部安全区）。ESM 实验性补丁仍为本地 WIP，未纳入本批。
- **build 36（`6805d65`，已推送并由用户真机确认官方 DeepSeek 路径可用；已被 build 37 取代）**：修复 build35 保存官方 DeepSeek API Key 后真机闪退。**真机确认（2026-12-25 14:42）：build36 安装后不再崩溃，成功进入程序，可见官方模型，`chat` 模式可正常对话。** 其余项（`standard` 模式、旧 Agent2API 迁移、手动多供应商等）未逐项确认。两份 `.ips` 均为 NodeMobile 主线程 `EXC_BAD_ACCESS / SIGSEGV at 0x0`：`v8::internal::JSSegments::Create → Builtin_SegmenterPrototypeSegment`，来自官方 `@deepseek-ai/dsh-llm-deepseek` 解析 `/models` 徽章时使用 `Intl.Segmenter`；small-icu NodeMobile 缺少 ICU break iteration 数据。修复：新增 `nodejs-project/patches/intl-segmenter-ios.mjs`（纯 JS `SafeSegmenter`/`installSafeIntlSegmenter`，不读取/调用原生，支持 grapheme/word/sentence、UTF-16 index、containing、可重复迭代）；`main.mjs` 在任何 DSH 模块加载前按 `process.config.variables.icu_small === true`（Fish Pocket 同思路）仅对 small-icu 安装，完整 ICU 保留原生，固定日志 `intl segmenter small-icu fallback installed`。另在 README 固化产品定位、固定三人分工与参考先行/不造轮子原则；ESM 支持仍为本地 WIP，不混入 build36。本地验证：Intl 回归 10/10（默认及 `--expose-internals` 模拟 app，覆盖 `icu_small=true/false/缺失/非布尔`）；`check.py` PASS（38 Swift、4 YAML）；后端 `.mjs` `node --check` 与 `git diff --check` 通过。真机仍需新包验证新填官方 Key 不崩、已有 Key 重启刷新目录不崩并能列出官方模型。
- **build 35（`02bee5f`，已由用户安装；官方 DeepSeek Key 路径触发 NodeMobile `Intl.Segmenter` 原生崩溃，由 build 36 修复）**：① 11 项 UI/交互修复：删除侧栏独立大「新会话」行，工作区＋改 30pt 轻底/44pt 热区；侧栏顶右与回收站顶右改原生 `ToolbarItemGroup` 裸按钮；`HMGlassChromeButton` 固定为 44pt 圆形；相机改黑底 UIKit host + 全屏深色/安全区覆盖以消除上下白边（待真机）；侧栏长按改原生 `.contextMenu` 保留 8 项动作/分组/禁用/destructive（末尾两项 Group 化避免 ViewBuilder >10）；标题胶囊菜单/模式/模型/权限从 `.sheet` 改根 ZStack 上层 anchored 玻璃浮层，不压聊天内容/无白底整页/自然高度，新增 `ChatHeaderPanels.swift`，ChatView 空态模式与 composer 权限优先回调走标题浮层、独立使用时回退旧 sheet；模式说明优先官方完整 description、完整换行；设置默认权限改完整原生二级选择页，与会话权限浮层分开；② 供应商与默认路由：彻底移除 Agent2API seed/env/Keychain API/旧补丁，`main.mjs` 启动时对旧用户设置 `settings/mutate` 精确 unset `providers.agent2api`、保留其它手动 providers（无旧项零写入、失败不阻启动、mock 9 场景通过）；官方 rc.4 内置 `deepseek-official`（DeepSeek API，凭据 ref `DEEPSEEK_API_KEY`，默认模型 `deepseek-flash`）成为默认入口，ProvidersView 固定显示“DeepSeek 官方”卡 + 专用 API Key 编辑页/SecureField + eye/Keychain，`saveOfficialDeepSeekKey` 写官方 `credentials/set` 后刷新目录；保存只校验 Key 非空，有效性与官方模型列目录待真机；自定义供应商新增改 UUID id/keyRef、单一 Identifiable route 强制重置表单、最新 settings 快照 + expectedRevision 单项合并与回读校验、引擎成功后写 Keychain；③ 新增 `.github/workflows/auto-retry.yml`：`workflow_run` 监听 `build-HarnessMobile` completed，仅 `actions: write`，只对 main push/dispatch、run_attempt<3、失败/取消且所有失败/取消 job 均未取得 runner/执行 step 的 queue-only 失败；先校验仍为最新 run 防 `cancel-in-progress` 旧 run 被重跑；failure 用 `gh run rerun --failed`，cancelled 用全量 rerun；推送到 main 后生效，触发链待实测。本地静态：`check.py` PASS（38 Swift、4 YAML）、后端 11 个 `.mjs` `node --check` 通过、`git diff --check` 通过；未编译未真机，CI 待确认。
- **build 34（`9f6038e`，CI/真机结果未确认，已被 build 35 取代）**：修复 build33 的 CI 编译失败。Run `51621067314`（attempt 3）的 `Build unsigned device app` 步骤退出码 65，GitHub 编译器注释唯一失败点为 `HarnessMobile/ChatView.swift:759:17: generic struct 'HMSegmentedPicker' requires that 'AttributedString' conform to 'Identifiable'`。为空态「Agent / 聊天」分段新增私有强类型枚举 `ChatEmptyStateMode: String, CaseIterable, Identifiable`（rawValue 保持 `standard`/`chat`、`id == rawValue`），调用改传 `.allCases` 与明确类型的 `Binding`，保持标题「Agent」「聊天」、`store.switchPreset(mode.rawValue)` 行为、样式及无障碍标签不变，不放宽 `HMSegmentedPicker` 泛型约束；其它调用点复查均传带 `Identifiable` 的强类型枚举。改动仅 `HarnessMobile/ChatView.swift`（+20/−6），版本升至 build 34；`check.py` PASS（37 Swift）、后端 11 个 `.mjs` 的 `node --check` 与 `git diff --check` 通过。本地无 Xcode，未编译未真机，CI 结果待用户确认。
- **build 33（`bbbae07`，CI 编译失败、未真机，已被 build 34 取代）**：① 会话顶栏第三轮（task-49，只改展示层）：真居中单层玻璃标题胶囊（第一行**会话标题 + `chevron.down`**，第二行**中文模式名 · 当前模型**），左圆玻璃返回/右圆玻璃控制台；点胶囊弹单层玻璃小卡片：`切换模式` / `选择模型` / `Agent 权限`（`chat` 模式隐藏）/ `会话操作…`（复用现有重命名/fork/归档/移回收站/彻底删除，运行中禁用并提示；危险权限二次确认）；② 模式全中文化：`standard`→标准模式、`chat`→聊天模式、`ptc`→PTC 模式、`minimal`→极简模式、`cordis/creative`→创造模式；界面（含预设选择列表）不露出原始英文 id；模式玻璃 sheet 仅列真实返回的非聊天预设，标题居中、圆形玻璃 ×、中文说明+✓；③ 空态真交互：`Agent | 聊天` 分段真切换；聊天模式隐藏模式胶囊并显示中文说明；Agent 模式显示 `标准模式 ⌄` 胶囊→模式玻璃 sheet；工作区胶囊→单层玻璃菜单（`添加工作区`→AddWorkspaceView；真实 `store.workspaces`+✓；点击 `startNewSession(in:)` 并同步 `defaultWorkspaceId`/胶囊标题/✓）；删重复 `chat` 胶囊与旧 `modeCard`；「添加内容」sheet 去掉模式/模型/权限组，只留附件/图片质量/命令；④ 侧边栏工作区分组可折叠（旋转 chevron，UserDefaults `harness-mobile.sidebar.collapsed-workspaces.v1` 记忆；搜索/筛选有命中临时展开，清空恢复）；⑤ 形状/材质统一：所有原生 `.toolbar` 内改裸 `Button+Image`，由系统给一层玻璃（无 `HMGlassChromeButton` 嵌套）；自定义 chrome 用 `HMGlassChromeButton` 单层 `.glassEffect(.regular.interactive(), in: .circle)`（系统决定尺寸，label padding 11）；模型/权限/添加内容/模式/会话操作/标题菜单/工作区菜单统一单层玻璃背景，内部扁平去嵌套白卡；`SettingsTeaRoomPage` 保存/停用位置文案不变，只把半截分隔线改整宽 `HMDivider`；⑥ 后端记忆对齐（task-50）：`nodejs-project/patches/web-ios.yml` 为 `chat` 保留官方 6 插件并加入官方 `agent-instructions`（maxBytes 65536），本地真实 `main.mjs`+mock OpenAI 实测 `chat` 的 global/project AGENTS.md 标记 false→true、工具白名单仍仅 `web_fetch`、`standard` 不变；桌面能力审计确认 `standard` 原已有 AGENTS.md/skills/子智能体/定时任务/goal/todo/文件工具/web_fetch 等；`AGENTS.md` 可放 `<HARNESS_MOBILE_DATA>/home/.dsh/AGENTS.md`（DSH_HOME）或工作区根，`standard` 可写、`chat` 读取；⑦ 茶话间实测 bug 修复：`tea-room` stdin 按 just-bash latin1 ByteString 原字节读取（管道/heredoc UTF-8 中文不再二次编码）、`append` 原文件无尾换行自动补 `\n`、`curl` 兼容 `-s/--silent/-S/--show-error/-sS`；help 补充说明；后端点回归 48a 19/19、smoke 8/8。`check.py` PASS（37 Swift）、全部后端 JS `node --check` 通过；未编译未真机。**Git HTTPS/远程 push 已按用户决定暂停，不在本批；next priority 桌面能力对齐（首选 web_search MCP，需用户给 Agent2API `/mcp/web-search` 详情 URL/鉴权，存凭据不进日志/仓库）。**
- 团队分工：`lead`（产品经理 + 技术负责人：需求/接口/审查/集成/发布/答疑）、`frontend-ios`（`HarnessMobile/**`）、`backend-ios`（本机 bash 执行层 `nodejs-project` 新模块）。

## 目录

```
.
├── project.yml                              XcodeGen 工程描述（iOS 17.0，SWIFT_VERSION 5.0）
├── HarnessMobile/
│   ├── HarnessMobileApp.swift               App 入口、环境（液态玻璃 Tab 开关）
│   ├── ContentView.swift                    3 Tab（原生液态玻璃 Tab 可切固定实底）、实底侧栏/海港蓝新建 Hero/工作区筛选/分组会话/回收站与归档入口/长按操作面板
│   ├── ChatView.swift                       聊天页：去气泡助手回复、实底悬浮输入栏、任务/目标/文件改动/每轮用量、统计条（composer 下方）、待发送图片缩略图+X、已发送图片用户右侧、草稿恢复、自动跟底、长会话尾窗
│   ├── ChatStore.swift                      官方 RPC 状态机：会话/流式/审批/模型/工作区/统计/草稿（drafts）/空白会话复用/删除与回收站/归档
│   ├── WebEngine.swift                      Cookie 握手、POST /api/<method>、普通 HTTP rawRouteJSON、/api/remote.mux WebSocket mux
│   ├── Theme.swift                          设计令牌（石白/石墨 + 海港蓝/青绿）+ hmSolid/hmCard 实底组件（除系统 Tab 外不再使用假 Material 玻璃）
│   ├── AppSettings.swift                    UserDefaults 偏好：外观、字号、步骤/用量显示、图片质量、液态玻璃 Tab 开关
│   ├── MarkdownView.swift                   轻量 Markdown 渲染、代码块、流式光标、blocks 缓存
│   ├── ModelPanelView.swift / EffortStardustSlider.swift   模型面板与原生星尘推理滑条
│   ├── CommandPaletteView.swift             斜杠命令面板、Agent 预设面板、目标操作、反馈条
│   ├── StatsOverlayView.swift               统计明细三页：会话统计 / Token 用量 / 上下文构成
│   ├── PermissionPickerView.swift           权限图标选择（盾牌+勾/铅笔/感叹号等）
│   ├── SessionDeleteConfirmSheet.swift      彻底删除确认 sheet
│   ├── SessionManagementView.swift          回收站 / 归档管理页（查看/恢复/彻底删除/取消归档/移入回收站）
│   ├── SettingsDetailPages.swift            设置语义单一二级页（外观/阅读与字号/会话显示/发送行为/默认权限/模型与供应商/图片与附件/存储与会话/诊断与关于）
│   ├── SettingsComponents.swift             grouped inset 设置组件（HMSettingsGroup/HMSettingGlyph/HMSettingControlBlock）
│   ├── HMSolidActionSheet.swift             实底统一操作面板（会话长按菜单，SF Symbols 图标）
│   ├── InteractivePopGesture.swift          原生 interactivePopGestureRecognizer 桥接（所有 pushed 页左缘右滑返回）
│   ├── ImagePreviewView.swift               图片全屏预览（关闭/分享/保存相册，待发送与已发送共用）
│   ├── ComposerAttachmentSheet.swift        实底 + 菜单（相册/图片质量/斜杠命令/暂未接入项）
│   ├── ImageAttachment.swift                相册图 ImageIO 缩略/方向/白底 sRGB JPEG 压缩
│   ├── ProvidersView.swift                  模型供应商/模型配置
│   ├── AIHubCrypto.swift / AIHubDirectClient.swift  AI Hub 直连 v2 加密底座、配对/E2EE 客户端与只读 sessions/workspaces 接口
│   ├── AIHubPairingInvite.swift / AIHubQRScannerView.swift  dshpair 二维码载荷解析、AVFoundation 扫码与直连候选筛选
│   ├── ExtensionsView.swift / WebSearchSettingsView.swift  扩展 Tab 与网页搜索获取（官方/自建 SearXNG+TinyFish 配置与测试）
│   ├── SettingsView.swift                   设置首屏 hub（5 个 section、9 个语义单一入口，无超长单页/无桌面占位）
│   ├── WorkbenchView.swift / AddWorkspaceView.swift / RemoteConnectionsView.swift / LaunchStatusView.swift / NodeHost.swift / Diagnostics.swift / KeychainStore.swift
│   └── ...
├── nodejs-project/
│   ├── package.json                         官方 @deepseek-ai/dsh 0.3.0-rc.4 及固定依赖、schemastery、@xrn1997/dsh-session-delete 0.23.0、jpeg-js、node-addon iOS shim
│   ├── main.mjs                             启动官方 web profile、shims/补丁 hooks（flock/sharp/attachment-local/删除插件解析/@vscode/ripgrep）、launchUrl 握手、provider 配置、状态/脱敏日志
│   ├── patches/web-ios.yml                  生效 overlay：默认 chat、关闭手机不适用项、listener 恢复插件、删除插件、禁用官方 subprocess/sandbox 并插入自研 iOS bash providers
│   ├── patches/attachment-local-ios.mjs     iOS 目录 fsync EPERM 窄补丁
│   ├── patches/plugins/listener-recovery.mjs 官方 webServer 监听恢复插件
│   ├── patches/plugins/ios-sandbox.mjs / ios-subprocess.mjs + ios-runtime/  自研 iOS subprocess/sandbox（just-bash；rg-tools 只读搜索、uname/id、M2a node worker/回退）
│   └── shims/flock-ios.mjs / sharp-ios.mjs / ripgrep-ios.mjs  iOS flock / 纯 JS JPEG sharp 兼容 / @vscode/ripgrep 虚拟路径
├── docs/ui-baseline.md                      UI Baseline v1（冻结的界面/交互/token/变更流程；参考先行）
├── docs/aihub-direct-architecture.md        AI Hub 直连 + 统一聊天架构设计稿（开源协议参考；闭源 App 仅截图观察）
├── docs/fixtures/aihub-e2ee-vectors.json    上游 dsh-mobile-plugin MIT 跨端协议测试向量（非生产代码）
├── tools/dev_checks/check.py                本地静态审查（非 Xcode 编译器）
└── .github/workflows/ios-unsigned.yml       CI：NodeMobile → npm install (ios/arm64) → XcodeGen → unsigned IPA
```

`HarnessMobile.xcodeproj`、`Info.plist`、`vendor/`、`nodejs-project/node_modules/` 为生成/下载/本地测试产物，不入库；`_ref/` 是本地参考仓库克隆（Fish Pocket 等），不入库。

## 构建流程（build-HarnessMobile）

1. `actions/checkout@v5`、`actions/setup-node@v5`（Node 24）；
2. 缓存/下载 `digidem/nodejs-mobile` `v24.24.0-0` iOS 预编译包（sha256 校验）→ `vendor/nodejs-mobile/ios/NodeMobile.xcframework`；
3. `nodejs-project/`：`npm install --omit=dev --os=ios --cpu=arm64 --ignore-scripts --no-audit --no-fund --loglevel=error`；
4. `python3 tools/dev_checks/check.py` 静态审查；
5. runner `xcode-27`，Xcode 27.2，`xcodegen generate`；
6. `xcodebuild` Release/iphoneos 关闭签名并嵌入 `NodeMobile.xcframework`，打包 unsigned IPA；
7. artifact：`HarnessMobile-ipa`、`build-log`；xcodebuild error 行写成 Actions annotations。产物用 SideStore / LiveContainer 等侧载。

Actions 排队/等机器可能很久（约半小时级），因此按里程碑攒改动、本地尽量验证后再推。

## 本地静态审查

```powershell
$repo='G:\IOS\Harness Mobile'
& 'C:\Users\Administrator\.dsh\dsh-runtimes\dsh-primary-runtime\dependencies\python\python.exe' "$repo\tools\dev_checks\check.py" --root $repo
& 'C:\Users\Administrator\.dsh\dsh-runtimes\dsh-primary-runtime\dependencies\node\bin\node.exe' --check "$repo\nodejs-project\main.mjs"
```

脚本只检查 Swift 括号配对/禁用小写 c char/import/重名、JS 语法、JSON/YAML；**不是编译器**，SwiftUI 类型/API 错误需 CI 的 Xcode annotations。

## 运行时数据（App 沙盒 `Application Support/harness-mobile/`）

- `node-host.json`：官方 web 引擎状态与 `launchUrl`（含一次性 token，勿外传）。
- `engine.log`：宿主与 DSH 引擎日志（token 脱敏）。
- `home/.dsh/`：`DSH_HOME`（官方 settings、sessions、profiles 等）。
- `workspace/`、`workspaces/<uuid>/`、`tmp/`：默认工作区/自建工作区/临时目录。
- `listener-recovery.request`：App 前台请求恢复监听的 marker。

## 架构要点

- **启动**：`NodeHost` 后台 Thread 调 `node_start(["node","--expose-internals", <bundle>/nodejs-project/main.mjs])`；`main.mjs` 以官方 `runCli` 启动 `--profile web --patch patches/web-ios.yml --no-open --host 127.0.0.1 --port 0`，捕获 launchUrl 认证后写 `node-host.json`。引擎未就绪只显示启动封面。
- **客户端**：`WebEngineClient` 用 Cookie 调 `POST /api/<method>`（`client-request` envelope）；普通 HTTP 插件路由用 `rawRouteJSON`；`WebEngineStreamMux` 走 `/api/remote.mux` WebSocket（`$events`、`workspace/follow`、`session/follow`）。
- **会话/模型**：`models/catalog`、`session/create`（可带已有空白 `sessionId` 复用，支持同 id 切 preset）、`session/selectModel`、`session/prompt`、`session/follow`、`session/list/rename/fork/search`、`workspace/*`、`agentTeams/setEnabled`、审批 `$events` 等。Agent 用官方 `standard`，聊天用官方 `chat`。
- **模型/图片**：供应商/模型/Key 在 Providers UI 配置（官方 credentials/settings）；图片经 Swift ImageIO 预压缩 + Node sharp-ios 纯 JS JPEG 兼容层 + attachment-local iOS 目录 fsync 补丁（build 20 真机确认可发）。
- **设置/外观**：首屏分组入口→二级页（外观 / 对话与显示 / 模型与供应商 / 诊断与关于）；**液态玻璃只控制底部 Tab**（ON 交给系统原生 Liquid Glass，OFF 固定实底）；其余 chrome 一律实底统一样式；浅/深/跟随系统、会话字号、步骤/展开/用量、默认权限、图片质量、繁忙发送 queue/steer。
- **会话能力**：空白会话复用（启动/新建/切 preset 不堆积），旧重复 blank 启动清理一次归档隐藏；官方归档 + 第三方删除插件提供回收站/恢复/彻底删除；侧栏长按可移入回收站/彻底删除；底部「回收站与归档」可查看/恢复/取消归档。
- **长会话**：消息区非懒加载 `VStack` + 最近 30 条尾窗 + 顶部逐批加载更早消息 + Markdown blocks 缓存，解决 LazyVStack 估算行高在流式时的清屏问题（待真机验收）。
- **统计/任务/目标/文件改动**：来自官方 `session/follow` 投影与工具结果；统计明细三页（会话统计/Token 用量/上下文）；每轮用量/编辑文件卡片只读展示。
- **本机 bash/Node 执行层**：build 22 真机确认 M1；build 23 真机确认 glob/grep rg、`uname`/`id`、M2a `node` 与真 Worker；build 24 真机确认 M2b 核心（Worker cwd/相对 fs/写边界 + 受限 `child_process` 同步/异步 shim）与越界写拒绝；build 25 真机确认 `$TMPDIR`/symlink 清理/硬链接源校验与只读离线 `git` 子集（`isomorphic-git`；只读 repo-local config，不处理全局 `core.autocrlf`、`.gitattributes`/LFS、rename 检测）；build 26 的 just-bash sql.js `sqlite3` 真机失败并导致 worker fd 崩溃，已废弃；**build 27 真机确认** Node 内置 `node:sqlite` 版 `sqlite3`（内存/持久化/写/外部路径拒绝/ATTACH拒绝/点命令拒绝/5次稳定全过；注意 Node 非硬沙箱、原生 sqlite 不受 JS fs 包装）与 `trackUnmanagedFds:false` 修复 fd `EXC_GUARD`（重复 node 命令无 fd 警告/重启）。build28 新增 `ChatTransport` 传输层抽象（为远程 DSH gateway 复用做准备，仅抽象未实现远程连接）。Node 非安全沙箱；build29 git 支持离线本地 init/add/commit/config/branch/checkout/switch（写边界限定 workspace/tmp；push/fetch/clone 等网络命令仍拒绝，凭据/认证/网络授权未实现）；build30 新增默认拒绝的显式网络授权门 + 只读 `curl`（GET/HEAD），以及仅用于局域网 FileBrowser 的 `tea-room` 命令（可读/写/追加/mkdir，需设置→茶话间启用并写 network policy；凭据仅 Keychain/沙盒 0600 运行配置，不打印）；curl 仍只读、GitHub push/凭据认证、通用 HTTPS 写入、Python/ffmpeg/PTY 等未做，网络默认关闭。
- **Web 搜索**：已移除 Agent2API 并改为官方 DeepSeek 路由；官方 `web_search` 可能随官方 API Key 可用，需真机确认。其它手动供应商的搜索/视觉 MCP 仍可用官方 `@deepseek-ai/dsh-mcp-client` streamable-http 接入，待用户提供资料再排期。
- **远程电脑**：Remote Tab 当前仅档案/占位，长期在本机 bash 之后实现。

## 命名

| 项 | 值 |
|---|---|
| 显示名 | Harness Mobile |
| Target / Scheme | HarnessMobile |
| Bundle ID | com.lemon1203.harnessmobile |
| URL Scheme | harnessmobile |
| 版本 | MARKETING_VERSION `1.0.0`；CURRENT_PROJECT_VERSION 以 `project.yml` 为准（当前 build 41，待 CI/真机验收） |

## 产品定位与协作分工（长期约束）

### 产品目标（用户确认）

- **纯自用、不上架、不分发**；这是长期项目，不追求几天做完，不因临时反馈反复返工。
- **一个 App：轻量但功能完整的手机本地 Agent + 自己实现的 AI Hub 直连远程电脑。** 不做成缩水版 Fish Pocket，也不把远程功能交给需要第三方中转的 App。
- **手机本机**：长期对齐桌面端完整 DSH/Agent 能力，同时做真正适合手机的原生场景（语音入口、高德导航、记数字等）；手机写代码只是附加能力，不是主线。
- **远程电脑**：手机直接连接自己搭建的 AI Hub/局域网/VPN，不经第三方云中转。电脑端只运行官方 DSH 桌面客户端 + 移动插件（当前用开源的 `dsh-mobile-plugin`，以后可以写兼容的自有插件），不维护自己的桌面客户端。
- **一套聊天 UI 同时服务本机和直连远程**：UI 只依赖统一领域模型和 `ConversationStore`，本机 DSH 与 AI Hub 的差异封装在各自 backend 适配器里；模型切换、审批、工具轨迹、附件等走同一套交互，能力差异用 `capabilities` 表达，不维护两套聊天界面。

### 固定分工（防止限流与越权）

- **用户：产品策划与最终验收。** 提需求、排优先级、描述真机现象和体验，决定“要不要、好不好用”。用户不需要懂代码，也不替团队选择底层技术方案。
- **lead：产品经理/技术负责人。** 把需求转成清晰范围和验收标准，定方向、架构和路线，选择参考实现，分派任务，逐行审核代码，统筹集成与发布；不越过前端/后端大包大揽写业务代码，不把技术选择题丢给用户。每次向用户只说明：这版改什么、怎么操作验收、结果如何反馈。
- **frontend-ios：唯一前端开发。** 负责 `HarnessMobile/**`：SwiftUI、交互、手机原生能力和聊天界面。
- **backend-ios：唯一后端开发。** 负责 `nodejs-project/**`：DSH 接入、iOS 运行时兼容层、协议与插件。
- **固定只有 `lead` + 一个前端 + 一个后端三个 agent 席位，不再新建或唤醒额外队友。** 此前误建的 `frontend-providers`、`frontend-settings`、`reviewer-swift` 永久停用。遇到上游 429 时检查已落盘改动，给原固定席位发短消息续做，不靠加人解决。

### 参考先行，不造轮子

- **每个需求和实现先找成熟参考**：本机 Agent、运行时兼容层、Provider、原生桥主要参考 Fish Pocket；聊天 UI、按钮层级和交互细节参考 LobsterAI（辅以 Apple HIG）；直连远程协议参考开源的 `dsh-mobile-plugin`/AI Hub；DSH 接口以当前官方源码、升级文档为准。使用哪个版本以我们当前依赖为准，不照搬旧版接口。
- **先研究为什么，再实现怎么做**：动手前写清“参考了哪个模块/文档、别人为什么这样做、约束和坑是什么、我们如何在自己的架构中实现”。能复用成熟开源依赖就复用，但**只学思路、架构和协议，不直接照搬源码、素材、提示词，也不靠猜或临时绕过**。Fish Pocket 的 DSH 版本较旧，只参考架构取舍，不复制其代码。
- **没有参考或必须偏离时，由 lead 明确记录依据和风险并向用户确认**，不能拍脑袋另造方案；用户只描述需求和验收结果，不承担技术选型。
- **小步本地验证，成批交付**：先做本地测试、静态审查和代码复核，攒成完整里程碑再推一次；用户只在稳定 IPA 上做产品验收，不再把半成品丢给用户一轮轮试。只有用户明确说“推送”才 commit/push，一次授权只对应一次推送。

## 约束与开发原则

- **不拍脑袋、闭门造车**：先查官方源码/文档/升级指南、Fish Pocket 等同平台成熟实现、上游 issue/社区修复方案；有依据再写最小 PoC，失败回到证据，不靠连猜。
- **参考思路/协议/交互，不复制源码、注释、图标、提示词、技能或素材**；能复用成熟开源依赖就复用。
- **证据分级**：严格区分【真机确认】【本地验证】【待验证/推断】；`check.py` 通过不等于编译/真机通过；失败不乐观更新。
- API Key/临时测试 Key 绝不进入仓库、README、HANDOFF、日志或 Actions；只经运行时环境/官方 credentials 保存；本地测试不调用真实模型/Key，不输出 launchUrl token。
- 只有用户明确说「推送」才 commit/push，一次授权一次推送；`HANDOFF.md` 是唯一最新交接文档，不提交。
- 更多状态、分工、接口契约与下一步见本地 `HANDOFF.md`。
