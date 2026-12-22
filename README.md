# Harness Mobile

仅自用的 iOS App：目标是在 iPhone 本机运行完整的 DeepSeek Harness（DSH）引擎，模型走自有 agent2api，后续加入自研协议的「远程电脑」页。

当前进度：

- **M0（已完成，真机确认）**：SwiftUI 空壳 + GitHub Actions 产出 unsigned IPA，iPhone 上可安装启动。
- **M1a（本次，待 CI 构建与真机验证）**：嵌入 Node.js for Mobile（Node 24.24.0），App 启动时在独立线程运行 `nodejs-project/main.mjs`，由脚本在 `127.0.0.1` 起一个临时端口 HTTP 服务并写出 `node-host.json`；App 轮询该文件后用 `URLSession` 请求 `/health`，界面显示 Node/V8 版本与健康检查结果。
- 尚未开始：DSH 引擎包加载、模型配置、聊天界面。

## 目录

```
.
├── project.yml                              XcodeGen 工程描述
├── HarnessMobile/
│   ├── HarnessMobileApp.swift               SwiftUI @main 入口
│   ├── ContentView.swift                    M1a 状态页（版本 + Node 运行状态）
│   └── NodeHost.swift                       启动 NodeMobile、轮询状态文件、HTTP 健康检查
├── nodejs-project/
│   ├── package.json                         ESM 声明
│   └── main.mjs                             Node 入口：HTTP /health + node-host.json
└── .github/workflows/ios-unsigned.yml       CI：取 NodeMobile → XcodeGen → 构建 → 打 unsigned IPA
```

`HarnessMobile.xcodeproj`、`HarnessMobile/Info.plist`、`vendor/` 均为生成/下载产物，不入库；`_ref/` 是本地参考仓库克隆，也不入库。

## 构建流程（build-HarnessMobile）

1. `actions/checkout@v5`；
2. 缓存/下载 `digidem/nodejs-mobile` 的 `v24.24.0-0` iOS 预编译包（sha256 校验），解压出 `NodeMobile.xcframework` 到 `vendor/nodejs-mobile/ios/`；
3. runner `xcode-27`，切换 `/Applications/Xcode_27.2.app`；
4. `brew install xcodegen`，`xcodegen generate`；
5. `xcodebuild` 以 `Release`、`iphoneos`、关闭代码签名构建，并把 `NodeMobile.xcframework` 嵌入 App；
6. `Payload/` + `zip -qr` 打出 `HarnessMobile.ipa`；
7. artifact：`HarnessMobile-ipa`（安装包）、`build-log`（完整构建日志）。

产物是 unsigned IPA，用 SideStore / LiveContainer 等侧载安装，不是 App Store 签名。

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
| runner `xcode-27`、`xcode-select -s /Applications/Xcode_27.2.app`、`brew install xcodegen` | Fish Pocket `.github/workflows/ios-build.yml` |
| 最低 iOS 17.0、`SWIFT_VERSION: "5.0"`、`MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` | Fish Pocket `app/project.yml` |
| 关闭签名构建真机 `iphoneos`、`Payload/` + `zip -qr` 打 unsigned IPA、上传 artifact | 本机已验证的 MyPlayer 仓库 `.github/workflows/build.yml` |
| Node 24 for iOS 预编译框架 | `digidem/nodejs-mobile` release `v24.24.0-0`，资产 `nodejs-mobile-ios-24.24.0-0.zip`，sha256 `79360cec946a2b1f5428da99ed184f21160260b73238a7ec8603a8d79e196341`；README 说明其 V8 在 iOS 上禁用 JIT、无指针压缩，A10/A10X SIGILL 已修 |
| `node_start(argc, argv)`、连续 argv 缓冲、在后台线程启动、Node 脚本作为 bundle 资源 | 官方样例 `JaneaSystems/nodejs-mobile-samples` 的 `ios/native-xcode-node-folder`（`NodeRunner.mm`、`AppDelegate.m`、README） |
| 专用线程 16 MB 栈、通过数据目录文件发布运行状态、Swift 侧轮询、本地 HTTP 服务只监听 `127.0.0.1` | Fish Pocket `app/DshIOS/NodeEngine.swift`、`engine/main.mjs`、`engine/boot.mjs`、`docs/architecture.md` |
| `NSAllowsLocalNetworking` 允许本机明文 HTTP | Fish Pocket `app/project.yml` 的 `NSAppTransportSecurity` |
| `@main struct ...: App` + `WindowGroup`、Info.plist 键 | MyPlayer `MyPlayerApp.swift` / `Info.plist`、Fish Pocket `app/project.yml` |
| `.gitattributes` | MyPlayer `.gitattributes` |

## 约束

- API Key 只由用户在运行时输入并保存到 iOS Keychain，绝不进入仓库或 Actions。
- 只参考 Fish Pocket / MyPlayer 的工程配置、架构与踩坑记录，不复制 Fish Pocket 的源码、图标、提示词或技能文件。
- 未经明确含「推送」二字的指令，不 commit、不 push。
