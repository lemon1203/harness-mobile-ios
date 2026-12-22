# Harness Mobile

仅自用的 iOS App：目标是在 iPhone 本机运行完整的 DeepSeek Harness（DSH）引擎，模型走自有 agent2api，后续加入自研协议的「远程电脑」页。

当前阶段：**M0（空壳 + CI 产出 unsigned IPA）**。源码里还没有引擎、网络层或模型配置。

## 目录

```
.
├── project.yml                              XcodeGen 工程描述
├── HarnessMobile/
│   ├── HarnessMobileApp.swift               SwiftUI @main 入口
│   └── ContentView.swift                    M0 最小页面（应用名 + 版本号）
└── .github/workflows/ios-unsigned.yml       CI：构建 unsigned IPA 并上传 artifact
```

`HarnessMobile.xcodeproj` 和 `HarnessMobile/Info.plist` 由 `xcodegen generate` 在 macOS runner 上生成，不入库。

## 构建

推送或手动触发 `build-HarnessMobile` workflow：

1. runner `xcode-27`，切换 `/Applications/Xcode_27.2.app`；
2. 安装/调用 XcodeGen，生成工程与 Info.plist；
3. `xcodebuild` 以 `Release`、`iphoneos`、关闭代码签名的方式构建；
4. 把 `HarnessMobile.app` 放进 `Payload/` 打成 `HarnessMobile.ipa`；
5. artifact：`HarnessMobile-ipa`（安装包）、`build-log`（完整构建日志）。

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
| 关闭签名构建真机 `iphoneos`、`Payload/` + `zip -qr` 打 unsigned IPA、上传 artifact | 本机已验证的 MyPlayer 仓库 `.github/workflows/build.yml`（`G:\BAK\IOS\2-iPlayer\_myplayer`） |
| `@main struct ...: App` + `WindowGroup` 入口写法 | MyPlayer `MyPlayerApp.swift`；Apple SwiftUI App 模板 |
| Info.plist 中 `UILaunchScreen`、`UIApplicationSceneManifest`、`CFBundleURLTypes`、`ITSAppUsesNonExemptEncryption` 等键 | MyPlayer `Info.plist`、Fish Pocket `app/project.yml` 的 `info.properties` |
| `.gitattributes` | MyPlayer `.gitattributes` |

## 约束

- API Key 只由用户在运行时输入并保存到 iOS Keychain，绝不进入仓库或 Actions。
- 只参考 Fish Pocket / MyPlayer 的工程配置与构建方式，不复制 Fish Pocket 的源码、图标、提示词或技能文件。
- 未经明确含「推送」二字的指令，不 commit、不 push。
