# Harness Mobile

仅自用的 iOS App：在 iPhone 本机运行 **官方 DeepSeek Harness（DSH）`web` profile**，SwiftUI 原生客户端直接调用官方 HTTP / WebSocket API；模型通过可配置的模型提供商（如自有 Agent2API）接入。长期还要实现自研协议「远程电脑」连接。

> 唯一现行开发交接文档是工作区根目录的本地 `HANDOFF.md`（不随仓库提交）：写有当前状态、三人分工、开发原则、验证证据、参考来源、下一步。本 README 只保留简介、目录与构建入口。

## 当前基线（2026-12-24）

- 历史已推送并真机确认：**build 22**（`e9f6a84`）删除功能与 bash M1；**build 23**（`22ccfdb`）glob/grep rg、`uname`/`id`、M2a `node` 真 Worker；**build 24**（`001b836`）真机确认 M2b 核心（`sync_rpc=available child_process=sync+async`、Worker cwd/相对 fs、execSync/spawnSync/async/timeout、嵌套 depth 2、glob/grep/rg）及非临时越界写/真 symlink 写穿 EROFS；**build 25**（`992d1c2`）真机确认 `$TMPDIR`/symlink/硬链接清理修复（A1–A5）与只读 git PoC（`git --version/status/log/diff/show/branch/rev-parse`、写/网络命令拒绝、只读不改仓库，B1–B3）。
- **build 26（`fe569d5`，已被 build 27 取代）**：含滚动静止/胶囊/左滑返回修复、触感 generator 预热；其 just-bash 内置 sql.js `sqlite3` 真机不可用（`globalThis.Function constructor is blocked`），文件型建库触发 worker 清理关闭受保护 fd 导致 App `EXC_GUARD/GUARD_TYPE_FD`，勿在 build26 使用 `sqlite3`。
- **当前批次 build 27（本提交，CI 待验证、未真机）**：① `sqlite3` 改用 Node 24 内置 `node:sqlite`（digidem full 版，真机确认 `v24.24.0 3.54.1`）实现离线 CLI，彻底不走 just-bash sql.js worker；限制 DB 路径到 workspace/tmp 可写根，拒绝 `ATTACH DATABASE`/`VACUUM INTO`/`load_extension`/危险 PRAGMA/点命令，支持 `-version`/`:memory:`/文件库读写/`-csv/-json/-header/-separator/-readonly/-bail`/stdin（无 `.tables/.schema` 等点命令；原生 `node:sqlite` 不受 JS fs 包装约束，Node 不是硬沙箱）；② 两处 `new Worker` 增加 `trackUnmanagedFds:false`，避免 worker 退出清理关闭宿主/受保护 fd（修复 build26 的 `EXC_GUARD` 崩溃）；③ 图片能力：相册上限 4→20（对齐官方 `maxImagesPerMessage=20`），新增相机拍照与 `.fileImporter` 普通文件导入（复制到工作区 `uploads/` 并在正文附相对路径让 Agent 读取），最新截屏经相册权限读取并在输入栏左上角给缩略图点击加入草稿（`PHPhotoLibraryChangeObserver`+回前台刷新，去重/忽略/权限降级，不自动上传）；④ 图片预览改版：主题化右上角关闭/分享/保存（作用于当前页）、未放大下滑关闭、会话级画廊（整会话图片左右滑、每页双指/双击缩放、底部 `1 / N` 页码）、1x 下自定义 pan 接管翻页/下滑、放大后交还 UIScrollView；单图缩略图 aspect-fit 完整不裁长截图；⑤ 用户消息文字+图片合并同一渐变气泡，单图完整显示，≥3 张默认折叠前2张+“+N”可点，展开 3 列网格（4张=3+1）+“收起”；⑥ 聊天详情切后台/回前台内容空白修复（前台越界 offset clamp、scenePhase 清理交互状态与重新贴底）；⑦ 单条消息跨 Markdown 块选区复制修复（连续非代码块合并为单 Text）；⑧ `+` 菜单重排：拍照 → 从相册选择图片 → 添加文件（统一“添加附件”卡片）→ 图片质量 → 斜杠命令最后；新增 `NSCameraUsageDescription`/`NSPhotoLibraryUsageDescription`。`check.py` PASS（34 Swift）；未编译未真机。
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
- **本机 bash/Node 执行层**：build 22 真机确认 M1；build 23 真机确认 glob/grep rg、`uname`/`id`、M2a `node` 与真 Worker；build 24 真机确认 M2b 核心（Worker cwd/相对 fs/写边界 + 受限 `child_process` 同步/异步 shim）与越界写拒绝；build 25 真机确认 `$TMPDIR`/symlink 清理/硬链接源校验与只读离线 `git` 子集（`isomorphic-git`；只读 repo-local config，不处理全局 `core.autocrlf`、`.gitattributes`/LFS、rename 检测）；build 26 的 just-bash sql.js `sqlite3` 真机失败并导致 worker fd 崩溃，已废弃；build 27 改用 Node 内置 `node:sqlite` 实现离线 `sqlite3`（注意 Node 非硬沙箱、原生 sqlite 不受 JS fs 包装；未真机）并用 `trackUnmanagedFds:false` 防 fd 清理崩溃。Node 非安全沙箱；curl/Python/ffmpeg/PTY 等未做，网络默认关闭。远程电脑会话拟复用聊天展示层，经可注入 transport 连接同款官方 DSH web gateway（目前仅调研，未实现远程连接）。
- **Web 搜索**：官方 `web_search` 在当前 Agent2API 自定义模型路由下缺 DeepSeek 凭据而被隐藏；Agent2API 面板已提供搜索/视觉 MCP，后续可用官方 `@deepseek-ai/dsh-mcp-client` streamable-http 接入，无需自写 provider；用户说先不管。
- **远程电脑**：Remote Tab 当前仅档案/占位，长期在本机 bash 之后实现。

## 命名

| 项 | 值 |
|---|---|
| 显示名 | Harness Mobile |
| Target / Scheme | HarnessMobile |
| Bundle ID | com.lemon1203.harnessmobile |
| URL Scheme | harnessmobile |
| 版本 | MARKETING_VERSION `1.0.0`；CURRENT_PROJECT_VERSION 以 `project.yml` 为准（当前 build 27，本批提交待 CI/真机验收） |

## 约束与开发原则

- **不拍脑袋、闭门造车**：先查官方源码/文档/升级指南、Fish Pocket 等同平台成熟实现、上游 issue/社区修复方案；有依据再写最小 PoC，失败回到证据，不靠连猜。
- **参考思路/协议/交互，不复制源码、注释、图标、提示词、技能或素材**；能复用成熟开源依赖就复用。
- **证据分级**：严格区分【真机确认】【本地验证】【待验证/推断】；`check.py` 通过不等于编译/真机通过；失败不乐观更新。
- API Key/临时测试 Key 绝不进入仓库、README、HANDOFF、日志或 Actions；只经运行时环境/官方 credentials 保存；本地测试不调用真实模型/Key，不输出 launchUrl token。
- 只有用户明确说「推送」才 commit/push，一次授权一次推送；`HANDOFF.md` 是唯一最新交接文档，不提交。
- 更多状态、分工、接口契约与下一步见本地 `HANDOFF.md`。
