# Harness Mobile

仅自用的 iOS App：在 iPhone 本机运行 **官方 DeepSeek Harness（DSH）`web` profile**，SwiftUI 原生客户端直接调用官方 HTTP / WebSocket API；模型通过可配置的模型提供商（如自有 agent2api）接入，后续加入自研协议的「远程电脑」页。

> **当前进度、架构细节、验证状态、参考来源、下一步与协作规则以工作区根目录的 `HANDOFF.md` 为唯一现行开发日志（本地文件，不随仓库提交）。** 本 README 只保留简介、目录、构建与静态审查入口。

## 目录

```
.
├── project.yml                              XcodeGen 工程描述（iOS 17.0，SWIFT_VERSION 5.0）
├── HarnessMobile/
│   ├── HarnessMobileApp.swift               SwiftUI @main 入口
│   ├── ContentView.swift                    启动封面 gating → 3 Tab（本机/远程/设置）；侧栏大标题/工作区筛选chips/分组会话容器；ChatDetailView 自绘左对齐身份头部
│   ├── LaunchStatusView.swift               启动封面/引擎状态（无 Tab）
│   ├── Theme.swift                          HM 设计系统：动态配色/圆角/间距/字体令牌、卡片/按钮/图标底座/品牌标/触感/动效基元
│   ├── MarkdownView.swift                   轻量 Markdown 渲染：标题/段落/列表/引用/分隔线/围栏代码块（复制+横滑）、行内样式、流式光标
│   ├── ChatView.swift                       聊天页：去气泡化助手回复、悬浮输入卡、思考/工具折叠与活动摘要、任务/目标/文件改动卡、每轮用量时间、权限菜单、+ 菜单/图片质量、斜杠命令面板、预设/目标 sheet、复制/分叉、底部统计条、自动跟随底部
│   ├── CommandPaletteView.swift             斜杠命令面板、Agent 预设底部面板、目标操作 sheet、命令反馈条
│   ├── AppSettings.swift                    本机偏好：外观（跟随系统/浅/深）、会话字号、步骤显示/展开、用量详细度、图片质量（UserDefaults）
│   ├── SessionDisplaySheet.swift            聊天页 ⋯ 会话显示面板（步骤/展开/用量/繁忙发送占位）
│   ├── ImageAttachment.swift                相册图缩略解码、白底 sRGB 渲染、标准/高质量预算内 JPEG 压缩
│   ├── ModelPanelView.swift                 底栏模型小面板：模型列表、推理档位滑条（松手提交）、智能体团队协作开关
│   ├── ProvidersView.swift                  模型管理：供应商列表 → 提供商编辑 → 获取/勾选模型 → 单模型能力/思考档位
│   ├── SettingsView.swift                   设置 Tab：主题外观/会话字号/新会话默认权限/模型供应商/诊断日志/本机信息/桌面端暂缓项说明
│   ├── AddWorkspaceView.swift               新建工作区（App 沙盒文件夹 + 官方 workspace/create、rename）
│   ├── WorkbenchView.swift                  工作台 sheet：文件列表/文本预览、上下文摘要、改动占位
│   ├── RemoteConnectionsView.swift          远程连接档案 + 每连接独立占位状态（M3 接协议）
│   ├── ChatStore.swift                      官方会话/模型/工作区/流式/$events 审批/提供商/工作台/会话统计/todos/goal/每轮用量状态机
│   ├── WebEngine.swift                      官方 cookie 握手、POST /api/<method>、/api/remote.mux WebSocket mux
│   ├── NodeHost.swift                       启动 NodeMobile、读 node-host.json、listener 检查 marker
│   ├── Diagnostics.swift                    脱敏运行日志复制
│   ├── KeychainStore.swift / EngineConfig.swift  旧固定配置/Keychain 兼容（部分遗留）
│   └── ...
├── nodejs-project/
│   ├── package.json                         依赖 @deepseek-ai/dsh 0.3.0-rc.4、dsh-fs-sandbox、dsh-llm-pi-ai、dsh-user-approval、schemastery、jpeg-js、@xrn1997/dsh-session-delete 0.23.0
│   ├── main.mjs                             启动官方 dsh web profile；捕获 launchUrl；cookie 握手；按需写 provider；发布状态/日志
│   ├── patches/web-ios.yml                  生效的 iOS overlay（默认 chat；关闭标题 LLM/retry；Fish Pocket 同款禁用项；listener 插件；插入第三方 session-delete 插件）
│   ├── patches/plugins/listener-recovery.mjs 官方 webServer 监听恢复插件（同端口 close+listen）
│   ├── patches/attachment-local-ios.mjs      iOS 补丁助手：对官方 dsh-attachment-local 0.3.0-rc.4 跳过会 EPERM 的目录 fsync（保留文件 fsync）
│   ├── patches/agent2api.yml                sdk-minimal 时代遗留（不再加载）
│   ├── shims/flock-ios.mjs                  iOS flock 替身（module.registerHooks）
│   └── shims/sharp-ios.mjs                  iOS 纯 JS JPEG 兼容层（供官方附件存储校验/缩放/编码）
├── tools/dev_checks/check.py                本地静态审查（括号/JS 语法/JSON/YAML 等，非 Xcode 编译器）
└── .github/workflows/ios-unsigned.yml       CI：NodeMobile → npm install (ios/arm64) → XcodeGen → unsigned IPA
```

`HarnessMobile.xcodeproj`、`HarnessMobile/Info.plist`、`vendor/`、`nodejs-project/node_modules/` 为生成/下载产物，不入库；`_ref/` 是本地参考仓库克隆（Fish Pocket 等），也不入库。

> build 19（本地未提交）起前端统一采用 `Theme.swift` 的设计令牌与通用组件；其余 SwiftUI 页面（侧栏、模型面板、设置、提供商、工作台、新建工作区、远程、启动封面）同步换肤。参考资料仅用于布局/交互/层级研究，不包含任何复制的源码或素材。

## 构建流程（build-HarnessMobile）

1. `actions/checkout@v5`、`actions/setup-node@v5`（Node 24）；
2. 缓存/下载 `digidem/nodejs-mobile` `v24.24.0-0` iOS 预编译包（sha256 校验）→ `vendor/nodejs-mobile/ios/NodeMobile.xcframework`；
3. `nodejs-project/` 执行 `npm install --omit=dev --os=ios --cpu=arm64 --ignore-scripts --no-audit --no-fund --loglevel=error`；
4. `python3 tools/dev_checks/check.py`；
5. runner `xcode-27`，`xcode-select -s /Applications/Xcode_27.2.app`，`brew install xcodegen`，`xcodegen generate`；
6. `xcodebuild` Release/iphoneos 关闭签名构建并嵌入 `NodeMobile.xcframework`；打包 unsigned IPA；
7. artifact：`HarnessMobile-ipa`、`build-log`；xcodebuild 的 `error:` 行写成 Actions annotations。

产物是 unsigned IPA，用 SideStore / LiveContainer 等侧载安装，不是 App Store 签名。

## 本地静态审查（没有 Xcode 时先跑）

```powershell
$repo='G:\IOS\Harness Mobile'
& 'C:\Users\Administrator\.dsh\dsh-runtimes\dsh-primary-runtime\dependencies\python\python.exe' "$repo\tools\dev_checks\check.py" --root $repo
& 'C:\Users\Administrator\.dsh\dsh-runtimes\dsh-primary-runtime\dependencies\node\bin\node.exe' --check "$repo\nodejs-project\main.mjs"
```

脚本只做 Swift 括号配对/禁用错误小写 c char/import/重名、JS 语法、JSON/YAML 解析；**不是编译器**，SwiftUI 类型/API 错误需 CI 的 Xcode annotations。

## 运行时数据（App 沙盒 `Application Support/harness-mobile/`）

- `node-host.json`：官方 web 引擎状态与 `launchUrl`（含一次性 token，勿外传）。
- `engine.log`：宿主与 DSH 引擎 stdout/stderr（token 脱敏）；含 `official web engine ready`、listener 插件日志。
- `home/.dsh/`：`DSH_HOME`（官方 settings、sessions、profiles 等）。
- `workspace/`：默认工作区；`workspaces/<uuid>/`：新建的工作区。
- `tmp/`：TMPDIR。
- `listener-recovery.request`：App 前台请求恢复监听的 marker。

## 架构要点

- **启动**：`NodeHost` 在专用 Thread 调 `node_start(["node","--expose-internals", <bundle>/nodejs-project/main.mjs])`；`main.mjs` 通过官方 `runCli` 以 `--profile web --patch patches/web-ios.yml --no-open --host 127.0.0.1 --port 0` 启动；`dsh web` 打印带 token 的 launchUrl，`main.mjs` 认证后发布到 `node-host.json`。引擎就绪前 App 只显示封面，不显示 Tab。
- **客户端**：`WebEngineClient` 用 cookie 调 `POST /api/<method>`（`client-request` envelope）；`WebEngineStreamMux` 走 `/api/remote.mux` WebSocket（`$events`、`workspace/follow`、`session/follow`）。
- **会话/模型**：`models/catalog`、`session/create`、`session/selectModel`、`session/prompt`、`session/follow`（含 `assistant-stream`）、`session/list`、`session/rename`、`session/fork`、`session/search`、`workspace/*`、`agentTeams/setEnabled`；审批走 `$events` 的 `approval/request` → `$events/result`（`allowed-once`/`rejected`/`next`）。
- **模型管理**：设置 → 模型 → 供应商列表 → 添加/编辑供应商（名称、Base URL、API Key）→ 获取 `/models` 弹窗勾选 → 逐模型配置文本/图片输入与思考档位 → `credentials/set` + `settings/update(llm-pi-ai)` 保存并刷新 catalog。
- **全局外观与会话显示**：设置 Tab 提供跟随系统/浅色/深色、会话字号、新会话默认权限（官方 `settings/update` 持久化 `permission.defaultPreset`，只影响新会话）；聊天页右上角 `⋯` 打开会话显示面板（工作步骤完整/简洁/隐藏、默认折叠/自动收起/始终展开、用量简洁/详细、繁忙发送暂缓占位）。用户偏好保存在本机 UserDefaults。
- **移动端对话/侧栏结构（build 21 本地）**：聊天页改为自绘专注头部（返回 + 预设身份标记 + 左对齐标题/运行状态 + 工作台/更多）；空白页提供 Agent/聊天两张模式卡、当前预设/工作区卡与可填入输入框的起步建议；输入区有聚焦高亮；侧栏提供整宽新建会话 Hero 卡、工作区筛选 chips 与按工作区分组的会话列表。长会话消息区用非懒加载 VStack + 最近 30 条尾窗，顶部可逐批加载更早消息，避免 LazyVStack 估算行高导致流式时清屏。
- **斜杠命令 / 预设 / 目标操作**：`+` 菜单提供相册、图片标准/高质量（仍遵守官方预算，不提供原图直传）、动态命令快捷插入；输入 `/` 显示官方 `commands/list` 返回的命令，执行走 `commands/execute`（不经过模型，不改 messages/isSending）；空白态可查看官方 `agentPresets/list` 预设并复用 `switchPreset` 新建会话；目标栏可暂停/恢复/编辑/清除（`goals/*` 官方 RPC，仅成功后刷新投影）。助手回复底部支持复制与分支；重新生成/反馈暂缓。
- **空白会话复用与会话删除**：App 启动/新建/切预设经 `createOrReuseBlankSession` 先刷新 `session/list`，把同工作区已有空白会话的 `sessionId` 传给官方 `session/create` 复用（官方支持同 id 切换 `agentPreset`），不再每次启动新铸空白；启动后 best-effort 归档本 App 工作区内重复 blank（保留一个）。官方无 `session/delete`，后端通过第三方 `@xrn1997/dsh-session-delete` 提供 `/api/dsh-session-delete-api/apply`（`delete` 移入回收站可恢复、`purge` 彻底删除），供侧栏长按删除会话调用。
- **会话统计条**：聊天输入区下方显示官方投影计算出的轮次、步数、输出速度、总 token、缓存命中率和上下文占用；数据来自 `session/follow` snapshot 的 `projections.values` 与按需 `session/projections`，公式对齐官方桌面端统计视图。
- **任务与目标**：同样从官方投影读取 `todos` 和 `goal`，输入区上方显示可折叠任务清单（已完成/进行中/待处理计数 + 条目）与未完成目标栏（进行中/已暂停/已阻塞 + 目标文本）；只读展示，不自行持久化。
- **活动摘要与每轮用量**：运行中的过程标题按官方 `step-process` 同类规则，按工具类别计数取前三类组合摘要（如“已读取文件，已搜索代码，修改了文件等，正在思考下一步”）；完成后的最后一条助手消息下方显示该轮累计 token 与结束时间，来源为官方 `assistant/message` usage 与 `turn/end` 事件。
- **文件改动卡片**：从官方 `tool/result` 的 `meta.diffs`（`path/oldText/newText`）按轮合并文件改动，成功完成时在助手回复下显示“已编辑 N 个文件 +X -Y”及逐文件增删行数；只列路径、无法确认真实前后正文时不编造行数。数据来源与 AI-HUB 的 `turn-facts` 同类，不依赖 iOS 上不可用的 git 子进程。
- **自动跟随底部**：聊天流式输出、工具步骤增加、轮次结束补充用量/文件卡片、输入区上方任务/目标栏出现时自动滚到底部；发送后 turn 尚未开始时先定位到最后一条用户消息，避免错误滚动到不存在的活动锚点。
- **工作台**：`workspaceFiles/list`（根 `path:"."`）、`workspaceFiles/read` 文本预览、`session/projections` 上下文；改动/终端占位（iOS 无 PTY）。
- **息屏恢复**：`patches/plugins/listener-recovery.mjs` 通过官方 `webServer` 服务对象在原端口 close+listen；Swift 回前台写 marker 并重建 WebSocket 与逻辑流。真机验证状态见 HANDOFF。
- **模型路由**：正式 `https://api.896698.xyz:8443/v1`（本地 Windows DNS 被丢弃时测试用 `http://192.168.123.2:3065/v1`）。测试 Key 只经环境变量运行时传入，不写入仓库/日志/文档；用户临时 Key 会删除。
- **图片附件**：官方 `dsh-attachment-local` 通过 `sharp` 校验、归一化和按预算缩放图片；sharp 无 `ios-arm64` 原生包，iOS jitless NodeMobile 也不能运行其多线程 Wasm。宿主用 `module.registerHooks` 将 `sharp` 指向纯 JS JPEG 兼容层 `jpeg-js`，Swift 侧先用 ImageIO 按最长边缩略解码并自动校正方向，再以白底 sRGB 渲染并按质量阶梯压到约 720 KiB，减少手机内存压力；普通文件/语音仍未接。
- **注意**：`AGENT2API_API_KEY` 环境变量缺失时 `main.mjs` 跳过自动 provider 配置，这是正常路径；用户在 Providers UI 里配置的 provider/Key 由官方凭据/设置保存。
- **Agent/聊天 preset**：Agent 用官方原版 `standard`；聊天用官方 `chat`；不再有自造 `ios` preset。overlay 禁用了 Fish Pocket 同款的手机不适用项（`harness-dev-context`、遥测/反馈、插件清单、Office 桌面组件等），不影响上下文压缩/会话持久化/文件工具/子代理。

## 命名

| 项 | 值 |
|---|---|
| 显示名 | Harness Mobile |
| Target / Scheme | HarnessMobile |
| Bundle ID | com.lemon1203.harnessmobile |
| URL Scheme | harnessmobile |
| 版本 | MARKETING_VERSION `1.0.0`；CURRENT_PROJECT_VERSION 以 `project.yml` 为准（最近 build 21，本地未提交；已推送最新为 build 20） |

## 约束

- API Key/临时测试 Key 绝不进入仓库、README、HANDOFF、日志或 Actions；只经运行时环境/官方 credentials 保存。
- 参考 Fish Pocket、官方 DSH、dsh-mobile-plugin、dsh-codex-effort-slider、WorkBuddy 等成熟项目，只参考思路/协议/交互，**不复制源码、注释、图标、提示词、技能或素材**。
- 未经用户明确含「推送」二字的指令，不 commit、不 push；一次授权一次推送。
- 高频重试上游模型可能导致风控/封号；先用本地 mock/单测/官方 API 冒烟验证，真实请求一次只发一个，不用正式 Key 做试验。
- 其余交接细节见本地 `HANDOFF.md`。
