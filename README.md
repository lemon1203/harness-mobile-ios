# Harness Mobile

仅自用的 iOS App：目标是在 iPhone 本机运行完整的 DeepSeek Harness（DSH）引擎，模型走自有 agent2api，后续加入自研协议的「远程电脑」页。

当前进度：

- **M0（已完成，真机确认）**：SwiftUI 空壳 + GitHub Actions 产出 unsigned IPA，iPhone 上可安装启动。
- **M1a（已推送，真机确认）**：嵌入 Node.js for Mobile（Node 24.24.0），App 启动时在独立线程运行 `nodejs-project/main.mjs`，由脚本在 `127.0.0.1` 起一个临时端口 HTTP 服务并写出 `node-host.json`；App 轮询该文件后用 `URLSession` 请求 `/health`，界面显示 Node/V8 版本与健康检查结果。
- **M1b（已真机确认）**：在同一个 Node 线程里加载官方 `@deepseek-ai/dsh 0.3.0-rc.4` 的 `sdk-minimal` profile，用 launch-time patch 加入自有的 `agent2api`（`openai-completions`）模型路由；把 DSH 的换行分帧 JSON-RPC stdio 桥接到进程内流，发送 `initialize`，`/health` 额外报告 `engine` 状态；界面显示「DSH 引擎已就绪」。iOS 不能加载原生 addon，用 `nodejs-project/shims/node-addon-require-builtin-ios` 顶替官方 `node-addon-require-builtin`。
- **M1c（真机已到聊天页；修复 flock 缺失后待复验）**：最小可聊天界面。首次启动配置 API Key（存 Keychain，启动 Node 前注入环境变量，不进仓库/日志）；聊天页通过本机 HTTP 接口向 DSH 发 `session/query`，轮询归一化后的 `assistant/message` 与 `turn/end` 事件，把用户/助手消息显示在气泡里。固定模型 `deepseek-v4.1-flash-1214-max`（测试网关 `/models` 实际返回的唯一模型）；M1c 的 patch 暂时禁用需要 PTY 的持久 shell 工具，工具与审批留给 M2。真机报 `UNKNOWN: flock is not supported on ios-arm64` 后，用 `shims/flock-ios.mjs` + Node `module.registerHooks` 顶替原生 flock（单进程内立即成功），本地真实网关调用通过。
- 尚未开始：真正的逐字流式输出（当前官方 SDK 的 `session.event` 只在本轮结束后给出完整 `assistant/message`）、多会话列表与历史持久化、模型切换、工具卡片与审批（M2）、语音、远程电脑。

## 目录

```
.
├── project.yml                              XcodeGen 工程描述
├── HarnessMobile/
│   ├── HarnessMobileApp.swift               SwiftUI @main 入口
│   ├── ContentView.swift                    根视图：未配 Key→SetupView；启动中→LaunchStatusView；就绪→ChatView
│   ├── LaunchStatusView.swift               引擎启动/失败状态页
│   ├── ChatView.swift                       聊天页：消息气泡、思考中提示、输入框
│   ├── SetupView.swift / SettingsView.swift 首次配置 Key；设置页替换/清除 Key
│   ├── ChatStore.swift                      本机聊天 API 客户端与消息状态
│   ├── KeychainStore.swift                  Keychain 存取 API Key
│   ├── EngineConfig.swift                   固定网关地址与模型名
│   └── NodeHost.swift                       启动 NodeMobile、注入 Key 环境变量、轮询状态文件与 /health
├── nodejs-project/
│   ├── package.json                         ESM；依赖 @deepseek-ai/dsh、dsh-llm-pi-ai、require-builtin 的 iOS shim
│   ├── main.mjs                             Node 入口：本机 HTTP API（/health、/api/chat、/api/chat/events）+ 宿主 DSH 引擎 + JSON-RPC
│   ├── patches/agent2api.yml                sdk-minimal 启动补丁：agent2api 模型路由（不含 Key）；M1c 禁用持久 shell 工具
│   ├── shims/node-addon-require-builtin-ios iOS 原生 addon 替身（--expose-internals 下的 requireBuiltin）
│   └── shims/flock-ios.mjs                  iOS 原生 flock 替身（单进程内 tryLockExclusive 直接成功，经 module.registerHooks 映射）
└── .github/workflows/ios-unsigned.yml       CI：取 NodeMobile → 安装引擎依赖 → XcodeGen → 构建 → 打 unsigned IPA
```

`HarnessMobile.xcodeproj`、`HarnessMobile/Info.plist`、`vendor/`、`nodejs-project/node_modules/` 均为生成/下载产物，不入库；`_ref/` 是本地参考仓库克隆，也不入库。

## 构建流程（build-HarnessMobile）

1. `actions/checkout@v5`；
2. `actions/setup-node@v5`（Node 24）；
3. 缓存/下载 `digidem/nodejs-mobile` 的 `v24.24.0-0` iOS 预编译包（sha256 校验），解压出 `NodeMobile.xcframework` 到 `vendor/nodejs-mobile/ios/`；
4. 在 `nodejs-project/` 执行 `npm install --omit=dev --os=ios --cpu=arm64 --ignore-scripts`，并断言 `node-addon-require-builtin` 解析到的是 iOS shim；
5. runner `xcode-27`，切换 `/Applications/Xcode_27.2.app`；
6. `brew install xcodegen`，`xcodegen generate`；
7. `xcodebuild` 以 `Release`、`iphoneos`、关闭代码签名构建，并把 `NodeMobile.xcframework` 嵌入 App；
8. `Payload/` + `zip -qr` 打出 `HarnessMobile.ipa`；
9. artifact：`HarnessMobile-ipa`（安装包）、`build-log`（完整构建日志）。

产物是 unsigned IPA，用 SideStore / LiveContainer 等侧载安装，不是 App Store 签名。

## 本地静态审查（没有 Xcode 时先跑这个）

```powershell
python tools/dev_checks/check.py
```

`tools/dev_checks/check.py` 只用 Python 标准库，检查：

- Swift 注释/字符串/插值掩码后的括号配对；
- Swift 中误写 C 的 `char`（应为 `c c har`）、指针泛型参数不是合法类型、未知 import、顶层类型重名、冲突标记；
- `nodejs-project` 下 `.mjs`/`.js` 的 `node --check`、`.json` 解析；
- `project.yml`、workflow、patches 的 YAML 解析（PyYAML 或 js-yaml 任一可用即可）。

CI 在 `xcodegen generate` 之前也会跑同一脚本；`xcodebuild` 的 `error:` 行会写成 Actions annotations，并连同完整日志一起放在 `build-log` artifact。

## 运行时数据（App 沙盒 Application Support/harness-mobile）

- `node-host.json`：Node 宿主的实际 HTTP 地址、Node/V8 版本、平台、pid。
- `engine.log`：宿主与 DSH 引擎的日志（含 initialize 结果、后续会话事件）。
- `home/.dsh/`：`DSH_HOME`，profile 与之后的会话 JSONL。
- `workspace/`：Agent 的工作目录。
- `tmp/`：`TMPDIR`。

## 聊天接口（M1c，只监听 127.0.0.1）

- `POST /api/chat`，body `{sessionId, text, timeZone}`：校验 API Key 环境变量已存在后，向 DSH 发 JSON-RPC `session/query`（`contentBlocks:[{type:"text",text}]`）。
- `GET /api/chat/events?sessionId=…&after=N`：返回序号大于 N 的归一化事件：
  - `{seq, type:"assistant", text}`：来自 `assistant/message`，文本取 `data.message.content` 中的 `text` 块；
  - `{seq, type:"turn_end", reason, detail?}`：来自 `turn/end`，`reason` 取 `data.reason.kind`。
- `approval/request` 目前明确回 `{outcome:"rejected"}`（审批 UI 留给 M2）。

## 命名

| 项 | 值 |
|---|---|
| 显示名 | Harness Mobile |
| Target / Scheme | HarnessMobile |
| Bundle ID | com.lemon1203.harnessmobile |
| URL Scheme | harnessmobile |

## 依据（不做无参考的决定）

| 决定 | 参考来源 |
|---|---|
| XcodeGen `project.yml` 结构、target `scheme: {}`、`info:` 生成 Info.plist | Fish Pocket 仓库 `app/project.yml`（`imsai-sh/fish-pocket`，main） |
| runner `xcode-27`、`xcode-select -s /Applications/Xcode_27.2.app`、`brew install xcodegen`、`actions/setup-node@v5` + Node 24 | Fish Pocket `.github/workflows/ios-build.yml` |
| 最低 iOS 17.0、`SWIFT_VERSION: "5.0"`、`MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` | Fish Pocket `app/project.yml` |
| 关闭签名构建真机 `iphoneos`、`Payload/` + `zip -qr` 打 unsigned IPA、上传 artifact | 本机已验证的 MyPlayer 仓库 `.github/workflows/build.yml` |
| Node 24 for iOS 预编译框架 | `digidem/nodejs-mobile` release `v24.24.0-0`，资产 `nodejs-mobile-ios-24.24.0-0.zip`，sha256 `79360cec946a2b1f5428da99ed184f21160260b73238a7ec8603a8d79e196341` |
| `node_start(argc, argv)`、连续 argv 缓冲、在后台线程启动、Node 脚本作为 bundle 资源 | 官方样例 `JaneaSystems/nodejs-mobile-samples` 的 `ios/native-xcode-node-folder`（`NodeRunner.mm`、`AppDelegate.m`、README） |
| 专用线程 16 MB 栈、通过数据目录文件发布运行状态、Swift 侧轮询、本地 HTTP 服务只监听 `127.0.0.1`（仅参考思路，代码独立编写） | Fish Pocket `docs/architecture.md` 及 `NodeEngine.swift` 的公开思路；本项目 `NodeHost.swift` 已重写为独立实现 |
| `NSAllowsLocalNetworking` 允许本机明文 HTTP | Fish Pocket `app/project.yml` 的 `NSAppTransportSecurity` |
| `@main struct ...: App` + `WindowGroup`、Info.plist 键 | MyPlayer `MyPlayerApp.swift` / `Info.plist`、Fish Pocket `app/project.yml` |
| DSH 0.3.0-rc.4 官方启动方式、`sdk-minimal` profile 与默认工具 | 本机安装包 `@deepseek-ai/dsh/README.zh.md`、`dsh-sdk-minimal/README.zh.md` 与 `cordis.patch.yml`、`docs/user/guide/python-sdk.zh.md` |
| 换行分帧 JSON-RPC 2.0、`initialize` / `session/query` / `session/prompt` 等消息形状 | `@deepseek-ai/dsh-sdk-protocol/README.zh.md`、`src/types.ts`；`dsh-sdk-jsonrpc-server/README.zh.md`、`src/index.ts`（传输默认 `process.stdin`/`process.stdout`） |
| `agent2api` 自定义 provider：`api: openai-completions`、`baseURL`、`apiKeyEnv`、`models` | `@deepseek-ai/dsh-llm-pi-ai/README.zh.md`「配置提供方路由」示例与字段表 |
| agent2api 开源实现 | `aimod-cc/Agent2API`（Rust，AGPL-3.0）：本地 AI 路由网关，统一 OpenAI / Anthropic / Images 接口；本项目只走它的 OpenAI 兼容 `/v1/chat/completions`。用局域网 `http://192.168.123.2:3065/v1/models` 实测返回唯一模型 `deepseek-v4.1-flash-1214-max`，经 DSH `sdk-minimal` 真实调用返回中文回复 |
| 聊天事件：`session/query` 返回 `{kind:"prompt",messageId}`；`assistant/message` 携带完整助手文本；`turn/end.reason.kind`；`session.status` | 本机 `@deepseek-ai/dsh-sdk-protocol/src/types.ts`、`dsh-session/src/known-event-types.ts`、`docs/persistence-catalog.zh.md`；另用本地 mock OpenAI 兼容服务实测 DSH 0.3.0-rc.4 的真实事件流（`assistant/message` 在步骤结束后到达，含 `stream` 分片记录） |
| iOS Keychain 存 API Key（`kSecClassGenericPassword`），Node 启动前用 `setenv` 注入环境变量 | Apple Security 框架公开接口；凭据须在 Node 启动前准备好（实测运行中改 `process.env` 后 DSH 凭据解析仍报 `MISSING_CREDENTIAL`） |
| 用 `node-addon-require-builtin` 读 Node 内部模块；iOS 无法加载原生 addon | `node-addon-require-builtin/lib/index.js` 的 `requireBuiltin` 接口；本机 `--no-addons` 实测失败点为该原生绑定，替换为 shim 后初始化成功 |
| iOS 上 DSH 会话持久化需要 `flock` | `@deepseek-ai/dsh-session-persistence-jsonl/lib/index.js` 写 Session 前调用 `@deepseek-ai/node-addon-system/flock` 的 `tryLockExclusive(fd)`；该包仅支持 linux/darwin 原生绑定，iOS 加载不到。App 内只有一个 Node 进程，跨进程互斥不需要，故 `shims/flock-ios.mjs` 对合法 fd 立即成功，并用 Node 24 的 `module.registerHooks` 重定向该导入。不同实现但同为单进程内放行的思路与参考项目 `engine/shims/flock.mjs` 一致，已注明 |
| 本地/CI 静态审查脚本；xcodebuild 失败时把 `error:` 行打成 annotations | 本仓库自己的 `tools/dev_checks/check.py`；CI 报错暴露方式参考 MyPlayer `build.yml` 的 `::error title=Xcode compiler::` 注解思路 |
| `.gitattributes` | MyPlayer `.gitattributes` |

## 约束

- API Key 只由用户在运行时输入并保存到 iOS Keychain，绝不进入仓库或 Actions。
- 只参考 Fish Pocket / MyPlayer 的工程配置、架构与踩坑记录，不复制 Fish Pocket 的源码、图标、提示词或技能文件。
- 未经明确含「推送」二字的指令，不 commit、不 push。
