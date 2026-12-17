# AfusektSwift

Android 版 **AfuseKt**（Emby / Jellyfin / 网盘媒体播放器，APK 3.4.5 逆向对齐）的
**iOS + tvOS SwiftUI 复刻 + 定制版**。XcodeGen 管理工程，Swift 5.9 / async-await，
无第三方依赖（仅系统框架：SwiftUI、AVKit、Combine、Network）。

## 定制功能落点对照表（四项全部落实）

| # | 定制功能 | 代码落点 |
|---|---------|---------|
| 1 | **解锁永久 PRO 权益**（isPro 门控全部放行） | `Sources/Core/Entitlements.swift`（EntitlementStore，默认 permanentPro=true）、`Sources/Core/FeatureFlags.swift`（聚合搜索/播放器高级设置/片头片尾跳过/多服务版本/TV 使用权五开关）、`Sources/Services/PurchaseService.swift`（PurchaseService 协议 + LocalUnlockPurchaseService，保留五个 Google Play 商品 ID，随时可换回 StoreKit）、`Sources/UI/SettingsView.swift`（「永久 PRO 已解锁」状态页） |
| 2 | **移除遥测与更新检查** | `Sources/Services/Telemetry.swift`（Telemetry 协议 + NullTelemetry 默认实现；代码保留埋点调用点但全部落空，无 Firebase/Crashlytics 等依赖；全项目无更新检查 UI/请求） |
| 3 | **绕过 TV 版登录** | `Sources/Network/OfficialAccountService.swift`（OfficialAccountService 协议 + RemoteOfficialAccountService（attemptd.work）+ **NoLoginAccountService**；`AccountServiceFactory.makeDefault()` 在 tvOS 返回免登录实现）、`Sources/App/RootView.swift`（`#if os(tvOS)` 直接进 `TVHomeView`）、`Sources/tvOS/TVHomeView.swift`（启动即媒体库首页；共享配置为空时的免登录快速连接兜底） |
| 4 | **iOS → Emby 局域网写入桥** | `Sources/Network/EmbyClient.swift`（写操作：RemoteSearch/Apply、Items MetadataEditor、Images 上传、Sessions/Playing/Progress、Playlists 写入）、`Sources/Services/WriteBridge.swift`（EmbyLANWriteBridge：App Group `group.com.attempt.afusekt` 共享服务器配置 + 写入队列 + 最近写入记录）、`Sources/Network/LANDiscovery.swift`（NetService/mDNS 封装，手动 IP 兜底在 `Sources/iOS/ServerSetupView.swift`）、`Sources/UI/WriteLogView.swift`（WriteLogView 状态展示页）、`Sources/Services/LibrarySync.swift`（资源库缓存同步给 tvOS） |

## 项目结构

```
ios/
├── project.yml                 # XcodeGen 工程描述（两个 target）
├── Entitlements/
│   ├── AfusektSwift-iOS.entitlements   # App Group: group.com.attempt.afusekt
│   └── AfusektSwift-tvOS.entitlements
├── Sources/
│   ├── Shared/               # 双平台共用（两个 target 都引用）
│   │   ├── App/
│   │   │   ├── AfusektApp.swift    # @main 入口
│   │   │   ├── RootView.swift      # 根路由（iOS：Setup→Library；tvOS：免登录直达）
│   │   │   └── AppState.swift      # 全局状态（配置/权益/遥测/账号服务注入）
│   │   ├── Core/
│   │   │   ├── Entitlements.swift  # EntitlementStore（permanentPro 默认 true）
│   │   │   ├── FeatureFlags.swift  # 五项 PRO 功能开关
│   │   │   └── AppSettings.swift   # 用户偏好（片头跳过等）
│   │   ├── Network/
│   │   │   ├── EmbyModels.swift    # EmbyServerConfig / EmbyItem / EmbyUser / WriteRecord 等
│   │   │   ├── EmbyClient.swift    # Emby REST（认证 + 读 + 写），X-Emby-Authorization 封装
│   │   │   ├── OfficialAccountService.swift  # 官方账号协议与两种实现
│   │   │   └── LANDiscovery.swift  # mDNS（NetService）局域网发现
│   │   ├── Services/
│   │   │   ├── Telemetry.swift     # Telemetry 协议 + NullTelemetry
│   │   │   ├── PurchaseService.swift # 购买协议 + 本地解锁实现
│   │   │   ├── WriteBridge.swift   # EmbyLANWriteBridge（App Group 写入桥）
│   │   │   └── LibrarySync.swift   # 资源库同步（移动端 → App Group → TV）
│   │   └── UI/
│   │       ├── LibraryView.swift     # iOS 媒体库（聚合搜索 PRO）
│   │       ├── DetailView.swift      # 详情 + 四项写操作入口
│   │       ├── PlayerView.swift      # AVKit VideoPlayer + 音轨/字幕菜单 + 进度上报
│   │       ├── SettingsView.swift    # 永久 PRO 状态 + 功能开关 + 恢复购买
│   │       └── WriteLogView.swift    # 最近写入记录展示
│   ├── iOS/                  # 仅 iOS target 引用
│   │   └── ServerSetupView.swift # Emby 服务器配置（发现 + 手动 + 认证）
│   └── tvOS/                 # 仅 tvOS target 引用
│       └── TVHomeView.swift      # tvOS 首页（免登录）+ 海报墙
└── README.md
```

## 两个 Target

| Target | 平台 | Bundle ID |
|--------|------|-----------|
| AfusektSwift-iOS | iOS 16.0+ | com.attempt.afusekt.ios |
| AfusektSwift-tvOS | tvOS 16.0+ | com.attempt.afusekt.tvos |

Info.plist 由 XcodeGen 生成到 `Info/`（已 gitignore）；两端共享
App Group `group.com.attempt.afusekt`，用于同步 Emby 服务器配置、
资源库缓存与写入记录。

## 生成与构建

```bash
brew install xcodegen
cd ios
xcodegen generate
open AfusektSwift.xcodeproj
```

构建要求：

- macOS + Xcode 15 或更新（Swift 5.9+，iOS/tvOS 16 SDK）。
- 真机运行需配置签名（工程默认 `CODE_SIGN_STYLE: Automatic`）；
  App Group 能力要求签名 Team 下注册 `group.com.attempt.afusekt`。
- 无模拟器以外的额外依赖；预览/运行任选一个 target 即可。

## 与 Android 版的行为对齐说明

- **会员体系**：对齐 Google Play 五商品（afusekt_monthly/yearly/lifetime/
  lifetime_pro/lifetime_pro_upgrade）与「官方角色 + tier」概念，但默认永久 PRO。
- **官方账号**（https://www.attemptd.work）：iOS 保留 RemoteOfficialAccountService
  （登录/资源库同步/观看历史同步的协议形状）；tvOS 默认跳过。
  外部依赖拍板（2026-12-17）：云同步/官方账号**保留 + 降级标注**——与兑换码/
  破解 APK 同属「外部依赖」风险类；会员页/设置已标注原厂服务器，服务不可用
  时优雅降级。Trakt 为第三方公共服务（用户自填 client 凭据），风险更低。
- **Emby 集成**：/emby/Items、/emby/Users、/emby/Shows 系查询、
  /emby/Items/RemoteSearch/Apply/{id} 写回均已覆盖；DLNA 投放未复刻。
- **更新检查**：Android 版为手动打开 GitHub releases；本定制版整体移除。

## CI（GitHub Actions，二进制构建全部在云端）

工作流：[.github/workflows/ios-ci.yml](../.github/workflows/ios-ci.yml)（仓库根目录）。
触发：push/PR 到 `dev`、`main`（**paths 过滤**：仅 `ios/**` 与 workflow 自身变更
触发，改 README/APK/逆向文档不占 runner）及手动 dispatch。**单 job
`build-and-package`**，按事件类型分流：

- **PR**：只跑双 target 模拟器编译验证（`continue-on-error` + 末尾统一判定，
  一次 run 同时暴露 iOS/tvOS 两侧全部错误）；xcbeautify 以 GitHub renderer
  输出，错误直接标注到代码行。
- **push/dispatch**：跳过模拟器编译（archive 本身验证编译），直接 Release
  archive 两个 target（免签名），按 IPA 规范打包：
  `AfusektSwift-iOS-unsigned.ipa` / `AfusektSwift-tvOS-unsigned.ipa`
  （顶层 `Payload/*.app`，AltStore/Sideloadly 可直接侧载），上传
  Actions Artifacts（保留 14 天）。**按平台分别收集**：一个平台 archive
  失败时另一平台的 ipa 仍会上传（`if-no-files-found: warn`），最终成败由
  Verify 步骤（带 `::error::` 平台标注）判定。`CURRENT_PROJECT_VERSION`
  取 `github.run_number`，产物可对应到具体 run。

工程与工具链约定：

- `runs-on: [macos-26, macos-15]` 双标签 + 显式选择 **Xcode 26.3**
 （两镜像均自带），避免 `macos-latest` 换镜像导致 SDK/编译行为漂移；
  晚间 macos-15 单标签池常整点抢不到 runner，双池提高命中率；
- XcodeGen（2.49.1）/ xcbeautify（3.2.1）从各自 GitHub Releases 下载固定
  版本二进制并做 **sha256 校验**，不走 brew；工具解压在 `$RUNNER_TEMP`，
  不污染仓库工作区；
- 稀疏检出只拉 `ios/` + `.github/`，不下载仓库根目录 ~246MB 的 APK；
- `concurrency` 仅 PR 取消进行中的 run，push 的结果不会被下一次 push 顶掉；
- `.xcodeproj`、`Info/`、构建产物都不入库（见 `.gitignore`）；
  `project.yml` 声明显式 scheme `AfusektSwift-iOS` / `AfusektSwift-tvOS`；
- 源码分层：`Sources/Shared`（双平台共用）、`Sources/iOS`（ServerSetupView）、
  `Sources/tvOS`（TVHomeView），各 target 只引用 Shared + 自己平台目录。

已知坑 / 后续：

- macOS arm64 标准池容量紧张时排队可达 ~10 分钟；**坚持标准池**，
  不切 `macos-latest-large` 大容量池（按倍率计费）。
- 未签名 .ipa 不含 App Group entitlement 的签名绑定，自签时要用支持重写
  entitlements 的工具（Sideloadly/AltStore 均可），否则 iOS ↔ tvOS 的
  App Group 配置同步不生效。
- 真机分发签名（p12 + mobileprovision secrets + `xcodebuild -exportArchive`）
  后续按需扩展。
