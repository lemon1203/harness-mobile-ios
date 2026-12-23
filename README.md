# Harness Mobile

仅自用的 iOS App：在 iPhone 本机运行 **官方 DeepSeek Harness（DSH）`web` profile**，SwiftUI 原生客户端直接调用官方 HTTP / WebSocket API；模型通过可配置的模型提供商（如自有 Agent2API）接入。长期还要实现自研协议「远程电脑」连接。

> 唯一现行开发交接文档是工作区根目录的本地 `HANDOFF.md`（不随仓库提交）：写有当前状态、三人分工、开发原则、验证证据、参考来源、下一步。本 README 只保留简介、目录与构建入口。

## 当前基线（2026-12-24）

- 最新已推送：**build 21**（commit `c1d82de`，CI 成功；包含 task-1~9：第一/二轮 UI、设置与主题、命令/预设/目标、长会话清屏、统计弹层、权限图标、星尘滑条、空白会话复用、删除插件接入；真机确认图片发送正常）。
- **工作区 build 22 已准备、待推送**：前端 task-10（草稿丢失修复、去紫配色、玻璃材质统一/开关、精致化重做）+ task-11（回收站/归档管理完整闭环）+ 后端删除插件解析修复 + **本机 bash 执行层 M1**（just-bash 3.6.2 自研 subprocess/sandbox provider；本地无 Key mock Agent 已跑通基础 bash 工具调用/真实文件写入/只读外目录拒绝/超时取消；未在 Xcode/真机运行）。所有改动尚未 commit/push，等用户明确“推送”。
- 团队分工：`lead`（产品经理 + 技术负责人：需求/接口/审查/集成/发布/答疑）、`frontend-ios`（`HarnessMobile/**`）、`backend-ios`（本机 bash 执行层 `nodejs-project` 新模块）。

## 目录

```
.
├── project.yml                              XcodeGen 工程描述（iOS 17.0，SWIFT_VERSION 5.0）
├── HarnessMobile/
│   ├── HarnessMobileApp.swift               App 入口、环境（玻璃开关）
│   ├── ContentView.swift                    3 Tab（本机/远程/设置）、侧栏固定玻璃头/海港蓝新建 Hero/工作区筛选/分组会话/回收站与归档入口
│   ├── ChatView.swift                       聊天页：去气泡助手回复、悬浮玻璃输入栏、任务/目标/文件改动/每轮用量、统计条（composer 上方）、草稿恢复、自动跟底、长会话尾窗
│   ├── ChatStore.swift                      官方 RPC 状态机：会话/流式/审批/模型/工作区/统计/草稿（drafts）/空白会话复用/删除与回收站/归档
│   ├── WebEngine.swift                      Cookie 握手、POST /api/<method>、普通 HTTP rawRouteJSON、/api/remote.mux WebSocket mux
│   ├── Theme.swift                          设计令牌（石白/石墨 + 海港蓝/青绿）+ 统一 Material 玻璃层 HMGlassRole/.hmGlass/HMSheetBackdrop 等
│   ├── AppSettings.swift                    UserDefaults 偏好：外观、字号、步骤/用量显示、图片质量、玻璃材质开关
│   ├── MarkdownView.swift                   轻量 Markdown 渲染、代码块、流式光标、blocks 缓存
│   ├── ModelPanelView.swift / EffortStardustSlider.swift   模型面板与原生星尘推理滑条
│   ├── CommandPaletteView.swift             斜杠命令面板、Agent 预设面板、目标操作、反馈条
│   ├── StatsOverlayView.swift               统计明细三页：会话统计 / Token 用量 / 上下文构成
│   ├── PermissionPickerView.swift           权限图标选择（盾牌+勾/铅笔/感叹号等）
│   ├── SessionDisplaySheet.swift            聊天页 ⋯ 会话显示面板
│   ├── SessionDeleteConfirmSheet.swift      彻底删除确认 sheet
│   ├── SessionManagementView.swift          回收站 / 归档管理页（查看/恢复/彻底删除/取消归档/移入回收站）
│   ├── ImageAttachment.swift                相册图 ImageIO 缩略/方向/白底 sRGB JPEG 压缩
│   ├── ProvidersView.swift                  模型供应商/模型配置
│   ├── SettingsView.swift                   设置：外观/玻璃材质/字号/默认权限/模型/诊断/桌面暂缓项
│   ├── WorkbenchView.swift / AddWorkspaceView.swift / RemoteConnectionsView.swift / LaunchStatusView.swift / NodeHost.swift / Diagnostics.swift / KeychainStore.swift
│   └── ...
├── nodejs-project/
│   ├── package.json                         官方 @deepseek-ai/dsh 0.3.0-rc.4 及固定依赖、schemastery、@xrn1997/dsh-session-delete 0.23.0、jpeg-js、node-addon iOS shim
│   ├── main.mjs                             启动官方 web profile、shims/补丁 hooks（flock/sharp/attachment-local/删除插件解析）、launchUrl 握手、provider 配置、状态/脱敏日志
│   ├── patches/web-ios.yml                  生效 overlay：默认 chat、关闭手机不适用项、listener 恢复插件、删除插件、禁用官方 subprocess/sandbox 并插入自研 iOS bash providers
│   ├── patches/attachment-local-ios.mjs     iOS 目录 fsync EPERM 窄补丁
│   ├── patches/plugins/listener-recovery.mjs 官方 webServer 监听恢复插件
│   ├── patches/plugins/ios-sandbox.mjs / ios-subprocess.mjs + ios-runtime/  自研 iOS subprocess/sandbox（just-bash，M1 离线白名单基础命令）
│   └── shims/flock-ios.mjs / sharp-ios.mjs  iOS flock 替身；纯 JS JPEG sharp 兼容层（jpeg-js）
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
- **设置/外观**：浅/深/跟随系统、会话字号、步骤/用量显示、默认权限（只影响新会话）、玻璃材质开关（默认开；关或系统 Reduce Transparency/Increase Contrast 时全量实底回退）。消息正文保持实底，避免长会话逐条 blur 掉帧。
- **会话能力**：空白会话复用（启动/新建/切 preset 不堆积），旧重复 blank 启动清理一次归档隐藏；官方归档 + 第三方删除插件提供回收站/恢复/彻底删除；侧栏长按可移入回收站/彻底删除；底部「回收站与归档」可查看/恢复/取消归档。
- **长会话**：消息区非懒加载 `VStack` + 最近 30 条尾窗 + 顶部逐批加载更早消息 + Markdown blocks 缓存，解决 LazyVStack 估算行高在流式时的清屏问题（待真机验收）。
- **统计/任务/目标/文件改动**：来自官方 `session/follow` 投影与工具结果；统计明细三页（会话统计/Token 用量/上下文）；每轮用量/编辑文件卡片只读展示。
- **本机 bash/Node 执行层（M1 本地验证通过）**：官方 `dsh-bash-sandbox` 通过可替换 `ctx.subprocess`/`ctx.sandbox` 执行；参考 Fish Pocket 用 just-bash 3.6.2 自研 iOS providers（不复制源码、不 fork/exec），支持离线白名单基础命令 + 工作区读写/其他只读 + 取消/超时 + 有界输出；M1 不做 Node/child_process、git、Python/ffmpeg、PTY/网络，后续 M2/M3；尚未真机验证。
- **Web 搜索**：官方 `web_search` 在当前 Agent2API 自定义模型路由下缺 DeepSeek 凭据而被隐藏；Agent2API 面板已提供搜索/视觉 MCP，后续可用官方 `@deepseek-ai/dsh-mcp-client` streamable-http 接入，无需自写 provider；用户说先不管。
- **远程电脑**：Remote Tab 当前仅档案/占位，长期在本机 bash 之后实现。

## 命名

| 项 | 值 |
|---|---|
| 显示名 | Harness Mobile |
| Target / Scheme | HarnessMobile |
| Bundle ID | com.lemon1203.harnessmobile |
| URL Scheme | harnessmobile |
| 版本 | MARKETING_VERSION `1.0.0`；CURRENT_PROJECT_VERSION 以 `project.yml` 为准（已推送最新 build 21；工作区已升 build 22，待用户“推送”后提交） |

## 约束与开发原则

- **不拍脑袋、闭门造车**：先查官方源码/文档/升级指南、Fish Pocket 等同平台成熟实现、上游 issue/社区修复方案；有依据再写最小 PoC，失败回到证据，不靠连猜。
- **参考思路/协议/交互，不复制源码、注释、图标、提示词、技能或素材**；能复用成熟开源依赖就复用。
- **证据分级**：严格区分【真机确认】【本地验证】【待验证/推断】；`check.py` 通过不等于编译/真机通过；失败不乐观更新。
- API Key/临时测试 Key 绝不进入仓库、README、HANDOFF、日志或 Actions；只经运行时环境/官方 credentials 保存；本地测试不调用真实模型/Key，不输出 launchUrl token。
- 只有用户明确说「推送」才 commit/push，一次授权一次推送；`HANDOFF.md` 是唯一最新交接文档，不提交。
- 更多状态、分工、接口契约与下一步见本地 `HANDOFF.md`。
