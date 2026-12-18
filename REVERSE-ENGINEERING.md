# AfuseKt 逆向分析报告

> 对象：[AttemptD/AfuseKt-release](https://github.com/AttemptD/AfuseKt-release)（仓库仅含 README 与 release APK，无源码）
> 样本：`Afusekt-release_3.4.5.apk`（70 MB，release tag `Afusekt-3.4.5`，包名 `com.attempt.afusekt`）
> 对照样本：`AfusektV-armRelease_4.0.1.2.apk`（TV 版，[AttemptD/AfuseKtV-release](https://github.com/AttemptD/AfuseKtV-release)，tag `AfuseKtV-4.0.1.2`）
> 参考：App Store 已在架的 iOS 版 **Afusekt**（`com.attempt.Afusekt`，1.2.0，2026-10-14 上架，支持 iPhone/iPad/Mac/Apple TV）
> 日期：2026-12-16

---

## 1. 工具链与反编译过程

| 步骤 | 工具 | 说明 |
|---|---|---|
| Java 运行环境 | Temurin JRE 21（系统仅有 Java 8） | 解压于 `tools/jdk-21.0.13.1+2-jre` |
| Java 源码反编译 | jadx 1.5.1（`tools/bin/jadx`） | `--no-res -j 4`；手机端 13054 类、TV 端 9432 类，错误 85/98 个（均为局部坏码，不影响定位） |
| 资源/清单解码 | apktool 2.11.1 | 产出 `apktool-out/`（AndroidManifest.xml、res/values*/strings.xml、smali） |

环境注意点（复现时用）：

- `~/.config`、`~/.cache`、`~/.local/share` 均为只读，jadx/apktool 需要
  `XDG_CONFIG_HOME` / `XDG_CACHE_HOME` / `XDG_DATA_HOME` 指向可写目录，否则启动即报
  `Read-only file system`。
- R8 混淆很重：应用类几乎全部落进默认包 `defpackage/`（手机端约 11 700 个单/双字母类名），
  定位功能主要靠 **字符串常量（尤其中文文案）、@Metadata 注解里的字段名、库引用** 三条线索。
- `com/attempt/afusekt/` 下仅 89 个文件保留原名（Application、Room 数据库、MPV 组件、Service 等），
  其余逻辑被混淆进 `defpackage/`。

产出目录：

```
jadx-out/          # 手机端 3.4.5 Java 源码
jadx-out-tv/       # TV 端 4.0.1.2 Java 源码（原版）
jadx-out-ultimate/ # 手机 Ultimate 破解版 Java 源码（§6）
jadx-out-tvpro/    # TV Pro 破解版 Java 源码（§6）
apktool-out/       # 手机端资源 + 清单 + smali
cmp/               # 对比中间产物（.so 反汇编、字符串表、重定位表）
```

## 2. APK 总体结构

- **3 个 dex**（classes/2/3.dex），Compose UI + Hilt/Dagger + Room + MMKV 存储 + Glide/Coil3 图片。
- **native 库**（lib/arm64-v8a）：
  - `libnative-lib.so` —— **会员/角色校验核心**（见 §3.1），另含 ISO 播放（`openPaidDisc`）、
    MPV 配置注入（`configureMpvPlayback`、`applyMpvVideoOutput`）、播放预览门控（`runPlaybackPreview`）。
  - `libmpv.so` + `libffmpegJNI.so` + libav* —— MPV/FFmpeg 播放核心；`libplayer.so`、`libafcr.so`（Afuse 安全相关）。
  - `libsmb2.so`（SMB）、`libbarhopper_v3.so`（字幕 OCR）、`libafuse_danmaku.so`（弹幕）、`libmmkv.so`。
- **资产**：Anime4K GLSL 着色器、mpv lua 脚本（`afuse_p5.lua`、`afuse_p7_guard.lua`、`afuse_native_dolby.lua`、`afuse_software_smooth.lua`）。
- **关键第三方**：Google Play Billing（billingclient）、Firebase（Analytics/Crashlytics/Installations/Sessions）、
  MLKit（Firelog）、OpenTelemetry API、Microsoft Identity（OneDrive/账号）、journeyapps 扫码、Trakt、OpenSubtitles。
- **权限**：INTERNET、`com.android.vending.BILLING`、AD_ID/AdServices、ACCESS_LOCAL_NETWORK、
  CHANGE_WIFI_MULTICAST_STATE（DLNA/局域网发现）、CAMERA（扫码）、NFC、FOREGROUND_SERVICE_DATA_SYNC 等。
- **官方服务器**：`https://www.attemptd.work`（Retrofit REST：`/api/auth/login`、`/api/v1/file/list?limit=100&page=` 等），
  负责账号体系、扫码登录、资源库同步、历史同步、角色（role）签发/刷新。

## 3. 四大功能点逆向结论

### 3.1 永久 PRO 权益（购买与离线校验体系）

**商品定义**（`defpackage/u53.java`，枚举，字段 = 商品 ID / 类型 / 订阅期）：

| 枚举 | 商品 ID | 类型 |
|---|---|---|
| MONTH | `afusekt_monthly` | subs（月订阅） |
| YEAR | `afusekt_yearly` | subs（年订阅） |
| FOREVER | `afusekt_lifetime` | inapp（永久会员） |
| FOREVER_PRO | `afusekt_lifetime_pro` | inapp（永久 PRO） |
| UPGRADE_PRO | `afusekt_lifetime_pro_upgrade` | inapp（会员升级 PRO） |

购买页入口在 `defpackage/mb.java`（未解锁时弹购买引导，其中一档直接打开
`https://c.fakamiao.top/shopDetail/aac86t` 商店页）；购买流程视图模型 `defpackage/n53.java`
（配合 billing 的 `zf7`=ProductDetails、`e53`/`v53`=结果 bean）。

**权益判定不在 Java 层，而在 native**：`com.attempt.afusekt.networkOffical.AesCryptNative`
（加载 `libnative-lib.so`）提供：

- `nativeIsFree / nativeIsMonth / nativeIsYear / nativeIsForever / nativeIsPro / nativeIsNotFree`
- 官方角色（role）体系：`beginRoleSession(account, token)`、`restoreOfficialRole(session)`、
  `hasOfficialRole()`、`refreshOfficialRole(...)`、`prepareRoleStorage(noBackupFilesDir, lastUpdateTime)`、
  `importLegacyRole(...)`、`nativeClearRoleData()`
- Google 侧：`nativeGoogleBegin/Apply/Retain/Configured/EligibleMask/Tier`
- 防篡改：`nativeVerifySignature(签名 SHA-256)`（校验安装签名者）、`checkMemoryIntegrityNative`、
  AndroidKeyStore HMAC（key 别名 `afuse.officialRoleCache.v1`）做 role 缓存 MAC
- 签名请求头：`X-Timestamp / X-Nonce / X-Signature / X-App-Version / X-Device-ID`（`protectedExchange`）
- 泛型门控助手：`resolvePaidPreference<T>(paidValue, freeValue, tier)`

**门控逻辑示例**（`defpackage/s86.java#b(Context)`，被购买弹窗等复用）：

```java
if (!AesCryptNative.canVerifyMembership()) return true;          // 无 native 校验能力 → 放行
return (token 为空 || hasOfficialRole() || nativeGoogleTier() != 0)
        ? false : true;                                          // 有官方角色或 Google tier → 已付费
```

设置项数据模型 `defpackage/tc9.java` 带 `isPro` 布尔字段；设置分组清单 `defpackage/bc8.java`
（G01–G14 通用、T01–T22 主题、P 图片、N 首页、D 详情、L 本地库、M 媒体服务、B 轮播）逐项标注是否 PRO。
PRO 覆盖：聚合搜索、播放器高级设置、片头片尾跳过、多服务版本、TV 端使用权、设置云同步等
（与 App Store 版描述一致：「Apple TV 使用需要永久会员或 Pro，月/年会员不包含」）。

> 逆向含义：只要让 `canVerifyMembership/hasOfficialRole/GoogleTier` 恒为「已解锁」，
> 即可整包解锁永久 PRO —— 这正是 iOS 定制版 `EntitlementStore.permanentPro = true` 的对应物。

### 3.2 遥测与更新检查

**遥测栈**（全部可在 iOS 版剔除）：

- Firebase Analytics（上报端点 `app-measurement.com/a`、`/s/d`）、Crashlytics、Installations、Sessions、datatransport；
- MLKit Firelog（`enableFirelog=true`，barhopper/文字识别组件自带）；
- OpenTelemetry API（`io.opentelemetry`）；
- Google AdServices：`ACCESS_ADSERVICES_AD_ID / ATTRIBUTION` 权限 + AD_ID 权限。

**更新检查**：无应用内自动更新。`defpackage/f05.java`（错误/状态对话框）与 `defpackage/i7.java`
在用户点「检查更新/新版本」时直接 `Intent.ACTION_VIEW` 打开
`https://github.com/AttemptD/AfuseKt-release/releases`；对话框文案键 `R.string.new_version`。

### 3.3 TV 版登录（AfuseKtV 4.0.1.2）

TV 版 README 明确：**资源库仅支持通过 AfuseKt 移动端同步；TV 端不提供注册入口**。
逆向证实登录是 **OAuth2 设备码（device code）流程**，服务器同为 `www.attemptd.work`：

- `defpackage/jo1.java` = 设备码响应 bean：`code / data / errno / error / message / state`；
- `defpackage/ko1.java` = token bean：`access_token / refresh_token / expires_in`（toString 为 `DeviceCodeData(...)`）；
- `defpackage/ek.java` = 登录页：`getQrcode` / `AuthDeviceCodeData(qrcode=...)` —— TV 展示二维码，
  手机端扫码授权；
- 关键文案（`tv0.java`、`vk2.java`、`z64.java`、`ft1.java`）：
  「登录 / 管理账号」「当前设备未登记，请重新登录」「登录设备查询失败，请重新登录」
  「光鸭登录状态已失效，请重新授权」「刷新授权已失效，请在手机端重新授权后同步资源库」；
- TV 端同样携带 `AesCryptNative` 会员校验（`w86`、`nf6`、`uj6` 等）——TV 使用权本身是 PRO 权益。

> 「绕过 TV 版登录」= 跳过设备码授权 + 免官方账号直接进入媒体库；
> 资源库改由 iOS 端经 Emby/共享配置直供（对应 iOS 版 `NoLoginAccountService` + `TVHomeView`）。

### 3.4 Emby 服务器局域网写入

Emby REST 端点散见于 `defpackage/`（148 个文件含 emby 引用），典型：

- 读：`/emby/Items`、`/emby/Users`、`/emby/Shows`、`/emby/videos/`（播放地址）、`/emby/Items/{id}/Images`
- **写**：`/emby/Items/RemoteSearch/Apply/{itemId}`（把 TMDB 刮削结果写回 Emby，见 `defpackage/gm4.java:454`，
  带 `??ReplaceAllImages=` 等参数）、`/emby/Users/...` 会话/进度上报
- 另有 `DLNAAvtivity`（DLNA 投放）与 `ACCESS_LOCAL_NETWORK` / `CHANGE_WIFI_MULTICAST_STATE` 权限支撑局域网发现。

配合官方服务器的资源库同步（`/api/v1/file/list?limit=100&page=` 等）构成
「移动端写 → 官方服务器/Emby → TV 端读」的链路。iOS 定制版把这条链路替换为
**iOS 端直接对局域网 Emby 写 + App Group 共享配置给 tvOS 端**（见 §4 功能 4）。

## 4. iOS 定制版交付（`ios/`）

由逆向结论驱动生成的 SwiftUI 双 target 项目（XcodeGen 管理，iOS 16+ / tvOS 16+，26 文件约 2 600 行，无第三方依赖）：

| # | 定制功能 | 代码落点 |
|---|---|---|
| 1 | 解锁永久 PRO 权益 | `ios/Sources/Shared/Core/Entitlements.swift`（`permanentPro` 默认 true）、`Shared/Core/FeatureFlags.swift`（五项 PRO 开关）、`Shared/Services/PurchaseService.swift`（协议 + 本地解锁实现，保留 5 个商品 ID，可换回 StoreKit）、`Shared/UI/SettingsView.swift` |
| 2 | 移除遥测与更新 | `Shared/Services/Telemetry.swift`（NullTelemetry；无 Firebase、无更新检查 UI/请求） |
| 3 | 绕过 TV 版登录 | `Shared/Network/OfficialAccountService.swift`（NoLoginAccountService，tvOS 工厂默认免登录）、`Shared/App/RootView.swift`（`#if os(tvOS)` 直达）、`tvOS/TVHomeView.swift` |
| 4 | iOS→TV 的 Emby 局域网写入 | `Shared/Network/EmbyClient.swift`（RemoteSearch/Apply、MetadataEditor、Images 上传、Playing/Progress、Playlists 写入）、`Shared/Services/WriteBridge.swift`（App Group `group.com.attempt.afusekt` 共享配置 + 写入队列 + 记录）、`Shared/Network/LANDiscovery.swift`（mDNS + 手动 IP 兜底）、`Shared/UI/WriteLogView.swift`、`Shared/Services/LibrarySync.swift` |

构建（需 Mac）：

```bash
# XcodeGen 任意版本即可（CI 用固定 2.49.1 release 二进制）
brew install xcodegen
cd ios && xcodegen generate && open AfusektSwift.xcodeproj
```

**分支与 CI**：开发在独立 `dev` 分支（远程 `cloud` = wtfdelphia/AfuseKt-mobile）；
所有二进制构建走 GitHub Actions（`.github/workflows/ios-ci.yml`，单 job，
`macos-15` + 固定 Xcode 26.3）：PR 只做双 target 编译验证（continue-on-error，
一次暴露两平台错误）；push/dispatch 直接 Release 归档并产出按 IPA 规范打包的
未签名 `AfusektSwift-{iOS,tvOS}-unsigned.ipa`（顶层 `Payload/*.app`，可侧载），
工件保留 14 天，`CURRENT_PROJECT_VERSION` = run number。paths 过滤：仅
`ios/**` 与 workflow 自身变更触发；稀疏检出不拉根目录 APK。`.xcodeproj`、
`Info/`、工具链与反编译产物（`tools/`、`jadx-out*/`、`apktool-out/`）均不入库；
TV 样本 APK（119 MB）超 GitHub 单文件 100 MB 上限，同样以 .gitignore 排除。

## 5. 关键类索引（便于后续复查）

| 类 | 位置 | 作用 |
|---|---|---|
| `u53` | `jadx-out/sources/defpackage/u53.java` | 5 个内购商品枚举 |
| `AesCryptNative` | `com/attempt/afusekt/networkOffical/AesCryptNative.java` | native-lib 会员/角色/签名校验门面 |
| `s86` | `defpackage/s86.java` | PRO 门控（`b(Context)`）与角色会话恢复 |
| `tc9` / `bc8` | `defpackage/tc9.java`、`bc8.java` | 设置项 isPro 模型 / 设置分组清单 |
| `n53` / `mb` | `defpackage/n53.java`、`mb.java` | 购买页视图模型 / 商店入口 |
| `f05` / `i7` | `defpackage/f05.java`、`i7.java` | 手动更新检查（打开 GitHub releases） |
| `gm4` | `defpackage/gm4.java` | Emby API 拼装（含 RemoteSearch/Apply 写回） |
| `jo1` / `ko1` / `ek` | `jadx-out-tv/sources/defpackage/` | TV 设备码登录 bean / token / 二维码登录页 |
| `jx4` / `t87` | `defpackage/jx4.java`、`t87.java` | 官方账号 members / Jellyfin 用户（entitlements、subscriptions）bean |

## 6. 三个破解版 APK 的逆向对比（2026-12-16 补充）

新上传样本：`AfuseKt_3.4.5_Ultimate_v8a.apk`（71 MB）、`AfuseKtV_4.0.1.2_Pro_arm64-v8a.apk`（120 MB）、
`AfuseKtV_4.0.1.2_Pro_armeabi-v7a.apk`（104 MB）。
`version-control-info.textproto` 显示源码 revision 与原版完全一致
（手机 `7a597af7…`、TV `963e074a…`）——即**同源码的增量破解**，不是新版本。

### 6.1 手机版 Ultimate：纯 native 层 16 字节补丁

反编译后 Java 类集合与原版**完全一致**（0 个增删），`s86`/`u53`/`AesCryptNative`/`mb`/`tc9`
逐文件 diff 全为 0。唯一实质差异在 `lib/arm64-v8a/libnative-lib.so`：**全文件仅 16 字节不同**，
两处 ARM64 函数尾部被改写（llvm-objdump + JNINativeMethod 重定位表定位）：

| 偏移 | 原函数 | 职责（由调用方反推） | 补丁后 |
|---|---|---|---|
| `0xa842c` | 会员状态/档位解析函数，被 `nativeIsPro`、`nativeIsForever`、`nativeIsMonth`、`nativeIsYear`、`nativeIsNotFree` 全部调用 | 计算当前会员档位 | `mov w0, #4; ret`（恒返回顶档） |
| `0xf06d0` | role 存储就绪检查，被 `hasOfficialRole`、`beginRoleSession`、`restoreOfficialRole`、`finishRoleMigration`、`prepareRoleStorage`、`importLegacyRole` 全部调用 | role 体系是否可用 | `mov w0, #1; ret`（恒真） |

效果：`canVerifyMembership → true`、`hasOfficialRole → true`、所有 `IsXxx` 谓词拿到档位 4，
于是 `s86.b()` 门控恒为「已付费」——**无需账号、无需购买、纯离线解锁全部 PRO**。

### 6.2 TV 版 Pro：dex 重排 + 签名校验 bypass + 遥测/更新裁剪 + SQL 兼容

- `libnative-lib.so` 与原版 **md5 相同**（TV 的 PRO 补丁全在 dex 层）。
- dex 被工具重处理过：231 个类反编译内容有差异（多数是重优化噪声），新增 2 个类
  （`compat/SqlCompat`、`ih8`=Firebase AppMeasurement 服务类被重新拆出）。
- **破解点**：`AesCryptNative.l(byte[])`（签名校验包装）由
  `e(); return nativeVerifySignature(bArr);` 改为 **`return true;`** ——
  重签名后原签名校验失败，直接放行（典型 re-sign crack）。
- **裁剪**：Getui 推送（igexin/GtcService/bindAlias/INSTALL_REFERRER 字符串全消失）、
  Firebase Analytics 的 wakeful service 路径、更新检查字符串（`update`/`versionUrl`/`versionContent`）。
- **SqlCompat（classes4.dex，2 KB 单类）**：把多行 `INSERT … (VALUES (…), (…))` 改写为
  `(SELECT ? AS column1,… UNION ALL SELECT …)`，兼容旧版 Android SQLite；
  调用点在 `xn3.java:682`、`m68.java:149/824`——全部是 **`lan_media_receipt`（局域网媒体写入回执表）**
  的查询，与功能 4「Emby 局域网写入」直接相关。
- TV 端 PRO 模型与手机不同：`nativeHasTvProSession` / `nativeBeginRoleRequest` / `nativeFetchRole` /
  `nativeApplyRole`——**TV Pro 会话由手机端授权下发**（对应「TV 版登录」与「TV 端使用权」两条权益）。
- 登录相关类（`ek`/`jo1`/`ko1`/`vk2`/`z64`/`ft1`/`tv0`）在 Pro 版中**逐字节未变**——
  设备码登录流程保留，绕过发生在权益判定层而非 UI 层。

### 6.3 对 iOS 定制版的参考结论

1. **「单一权益源」设计被验证**：手机版只在 native 最底层改档位/role 两个常量即全局解锁；
   iOS 版 `EntitlementStore.permanentPro` 是同一思路的 Swift 实现。
2. **签名/账号依赖可整体 bypass**：TV 版 `l() → true` 对应 iOS 版不依赖签名校验与官方账号即可运行。
3. **旧设备 SQL 兼容**：SqlCompat 说明 TV 侧老安卓跑多行 VALUES 会炸；iOS 版资源库缓存走
   App Group + Codable（无 SQLite 手写 SQL），天然规避。
4. **遥测/更新裁剪**与 TV Pro 做法一致（NullTelemetry + 无更新入口），方向正确。
5. **TV Pro 会话**概念对应 iOS 版 `FeatureFlags` 的「TV 使用权」门控；若将来要做
   「手机授权 TV」的真跨端联动，可参考 `nativeBeginRoleRequest/nativeFetchRole` 的请求-下发模型。

## 7. 已知限制

- jadx 对 85（手机）/98（TV）个类报告坏码（多为 R8 生成的复杂协程状态机），关键路径已通过
  smali/字符串交叉验证，不影响本报告结论。
- iOS 项目在 Linux 上只做了静态校验（YAML 可解析、无空文件、类型自洽检查），
  真正编译验证需在 Mac 上 Xcode 完成。
- `libnative-lib.so` 内部算法（role 加密、签名白名单）未进一步反汇编到指令级；
  如需「改包内签名/伪造 role」级别的深度定制，可再对 `.so` 做 Ghidra 分析。