# PLAN-REMAINING：batch4 之后的剩余工作总规划（修正版）

> 日期：2026-12-17（修正：4b-0 `2c0388c` 与 4b `68eaa78` 已落地核实）。
> 基准：`ios/Sources/` 55 文件约 15 900 行（HEAD=62c61e1，dev 分支，工作区
> 干净；CI 已切 macos-26-intel 标准池）。
> 上游台账：`GAP-ANALYSIS.md` §5（R1–R11，已全部消化或挂账）、
> `PLAN-PRO-GAP.md`（G1–G18；G1–G11、G16–G18 已实现）、
> `PLAN-BATCH4.md`（4a 已实现；G12a/G15 经 4b 实现）、
> `GAP-ROUND2.md`（覆盖矩阵 + N1–N10 + 打磨项）。
> 本文是**批次派发视角的收口文档**：把台账里所有未实现项合并成
> 「剩余工作池」，给出排序、规格与派发约束。与 GAP-ROUND2 冲突时以
> GAP-ROUND2 的锚点核实为准；与 PLAN-BATCH4 冲突时以本文为新排序。

## §0 现状基线（以代码为准）

| 层 | 现状 | 规模 |
|---|---|---|
| 导航/首页 | TabView 五 tab 可配置 + 三态首页 + 轮播细配 + 继续观看（合并去重 ≤30）+ Trakt 日历分节 + **自定义栏目分节（4b）** + 骨架屏（4b-0） | `iOS/RootTabView.swift`、`iOS/HomeView.swift`（737 行） |
| 服务器/线路 | 多服务器（App Group JSON + Keychain token）+ 多线路回退链 + 局域网优先 + 线路导出导入 + Jellyfin 探测 + mDNS | `Shared/Services/ServerManager.swift`（332 行） |
| 内容源 | ContentSourceProvider 协议 + Alist/WebDAV/Strm + **115/123 网盘（4b）** + 浏览器（SecretStore 转敏感字段） | `ContentSourceProvider.swift`（530 行）、`PanCloudProvider.swift`（407 行） |
| 资源库/详情 | 分面/网格/排序/年份类型筛选/角标 + 详情全量 + **外部平台评分两源（4b-0）** | `Shared/UI/LibraryView.swift`（626 行）、`DetailView.swift`（1 195 行） |
| 播放器 | 倍速/手势/定时关闭/连播/续播/PiP/截图/直链 + Trakt 推送 + **片头片尾时长配置（4b-0）** + **首选字幕语言选轨（4b-0）** | `Shared/UI/PlayerView.swift`（1 123 行） |
| 字幕/弹幕 | 大小/延迟/位置/记忆/ASS 覆盖 + 在线字幕三源 + 语言匹配器；弹幕设置 + 本地导入 + 在线 API | `SubtitleProvider.swift`、`DanmakuOverlay.swift`、`DanmakuAPIService.swift` |
| 库管理 | 库级刷新/扫描 + 差异删除 + 后台刷新队列 | `LibraryRefreshQueue.swift`（143 行） |
| TV 链路 | 发送到 TV + 栏目显隐排序 + 自定义栏目下发（4b）+ 字体下发（**接收停用待配对**）+ tvOS 免登录 | `SendToTVService.swift`（375 行）、`tvOS/` 2 文件 |
| 自定义栏目 | CustomSectionStore + Resolver + 编辑器（排序/导入导出/发送 TV）+ tvOS 渲染 | `CustomSectionStore.swift`（204 行）、`iOS/CustomSectionsEditorView.swift`（311 行） |
| 账号/会员/同步 | 官方账号全量 UI + 卡密/恢复购买 + APP 配置云同步 | `iOS/AccountView.swift`、`MembershipView.swift`、`CloudSyncService.swift` |
| 第三方 | TMDB（轮播/搜索/一键详情/popular/genreDiscover）+ Trakt（设备码/日历/历史/推送/评分/fetchRating） | `TmdbClient.swift`（242 行）、`TraktClient.swift` |

结论：**主干 + 4b-0 + 4b 全部闭环**。剩余工作池 = 台账挂账（G12b/G13/G14b/G13b）
+ 通道安全（G10 配对码/HMAC、listener 架构反转、Y1/Y2）+ TMDB 小缺口
（T1–T3）+ 第二轮新差距（N4–N10）+ 打磨项（P-d–P-h）+ 新缺口 12 项（§4.7）。
无 P0。

## §1 剩余工作池总表

| # | 来源 | 内容 | 级别 | 归批 |
|---|---|---|---|---|
| G10P | PRO-GAP G10 | 配对码 + HMAC 签名通道（`.font`/`.lines` 恢复、customSections 入签名） | P1 | **4c-0** |
| ARCH | 代码遗留 | SendToTV 架构反转：TV 开 listener、手机主动 POST（现手机后台挂起→TV 拉不到） | P1 | **4c-0** |
| Y1 | 审查 | fetchPayload 竞态：接收端按 endpoint 存 URLSessionTask，新拉取 cancel 旧任务 | P1 | **4c-0** |
| Y2 | 审查 | 多手机并发 last-write-wins 语义注释 | P2 | **4c-0** |
| T1–T3 | ROUND2+ | TMDB 小缺口包（trendingWeek 接线 / iOS 首页栏目显隐排序 / 分类流行入口） | P2 | 4c-1 |
| X1 | 新缺口 | **批量编辑剧集 + 同步重命名源文件**（`batch_episode_*` ~45 条，最大未消化组） | P1 | 4c-2 |
| G12b | BATCH4 | 云盘 天翼 + 光鸭（含光鸭重新授权流） | P2 | 4c-3 |
| G14b | BATCH4 | Bangumi 番剧集成（共 %d 话 / 尚未播出 / 仅动漫生效；可砍） | P2 | 4c-3 |
| G13 | BATCH4 | Plex 映射层（PlexClient + PlexItemMapper → EmbyItem） | P2 | 4c-4 |
| G13b | BATCH4 | 飞牛 Emby 兼容接入（~100 行）；原生 API 缓做 | P2 | 4c-4 或机动 |
| N4 | ROUND2 | 媒体服务历史设置（平铺/按服务/时间线分组） | P2 | 4c-5/机动 |
| N6 | ROUND2 | 资源库全维度筛选（4K/蓝光/播出状态/缺集/收藏） | P2 | 4c-5/机动 |
| N7 | ROUND2 | 线路云端同步 + 首选服务排序 + 延迟展示 | P2 | 4c-5/机动 |
| P-d–h | ROUND2 | 无障碍复查 / TV 焦点 / Haptics 扩展 / 证书弹窗 / 图标主题 | P2 | 4c-5 |
| X2–X12 | 新缺口 | AI 刮削、搜索选项、字幕字体、图片代理、播放器小项包等（§4.7） | P2 | 4c-5/机动/缓做 |
| N5 | ROUND2 | 最近观看 WidgetKit 小组件（唯一动 project.yml） | P2 | 单独批 |
| N8 | ROUND2 | 投屏（AVRoutePickerView，iOS-only） | P2 | 4c-5 |
| N9 | ROUND2 | 密码锁（LocalAuthentication）；APP 语言缓做 | P2 | 4c-5 |
| N10 | ROUND2 | 流媒体平台分节（本地显隐排序壳）；计划任务缓做 | P2 | 4c-5 |

## §2 4b-0 已落地核对（2c0388c，+303/−17，11 文件）

### N1 片头片尾时长配置 + 自动跳转 —— ✅ 与规格一致
- `AppSettings.introSeconds`/`outroSeconds`（AppSettings.swift:164-184，
  默认 30/10，进云快照 export/import）；SettingsView 播放器节 Stepper
  （0–300s 步长 5）。
- `PlayerView.skipIntro()` 读配置（PlayerView.swift:758-760）；片尾阈值读
  `outroSeconds`（:962-964，下限 5 防 0 值失效）；自动跳转**复用既有
  autoNextEpisode 开关 + 片尾提示条**（:966-967）——正是「别新写计时器」预警。
- 差异：无。

### N2 详情页外部平台评分 —— ✅ 略超规格
- `DetailView.externalRatingsSection`（DetailView.swift:233-234：
  `showExternalRatings` 开且 TMDB★/Trakt★ 至少一源，皆无即隐藏）；
  `TraktClient.fetchRating`（TraktClient.swift:344）未登录降级 api-key，
  404/解析失败返 nil；设置开关 SettingsView.swift:805。
- 差异：评分仅详情展示，未在播放器「正在播放」处复用——可接受，记录在案。

### N3 首选字幕语言 —— ✅ 略超规格
- `defaultSubtitleLanguage`（AppSettings.swift:167/195）；
  `SubtitleLanguageMatcher`（SubtitleProvider.swift:17）**宽松匹配器，
  选轨与搜索排序共用**（规格只要求 SubtitleSearchView 加权，实现更优）；
  `PlayerView.applyPreferredSubtitleIfNeeded`（:888-898）标志位防重复 +
  换集重置（:689/:933）。
- 差异：无。

### P-a–c 打磨 —— ✅
- `HomeSkeletonView` 骨架屏（HomeView.swift:83/:659）；搜索空态
  （SearchView）；`PosterCell` 无障碍合并朗读 + 播放器手势 hint +
  标记已看/发送 TV haptics（`#if os(iOS)`）。

## §3 4b 已落地核对（68eaa78，+1170/−11，11 文件）

### G12a 云盘 115 + 123 —— ✅
- `PanCloudProvider.swift`（407 行：Pan115Provider + Pan123Provider）。
- 115：proapi.115.com + `ct=directory/file` + Cookie/X-115-Device 头；
  路径→fid 逐级解析+缓存；200 条截断；分享链不直读（`alist_dialog_tips`
  兜底文案语义）——与 PLAN-BATCH4 规格一致。
- 123：open-api.123pan.com `/xpan/file/list` Bearer；签名 URL 缓存 25min。
- 凭据复用现有 token 字段走 SecretStore；**协议 `fileURL` 改 async throws
  是唯一协议级变更**（Alist/WebDAV 零下游改动）；失败经 EmptyStateView
  重试降级。tvOS 自动可用（Shared）。
- 差异：115 分享链直读仍不做（不复刻清单在案）。

### G15 自定义栏目 —— ✅
- `CustomSectionStore.swift`（204 行，`afusekt.custom.sections`）+
  `CustomSectionResolver`（@MainActor，单栏目失败独立降级）。
- `CustomSectionsEditorView.swift`（311 行：增删/EditButton 排序 onMove:66/
  表单/导入导出/发送到 TV）。
- `TVControlPayload.customSections` 可选字段（SendToTVService.swift:52-54）+
  `TVControlKind.customSections` 新 case（:37）；tvOS 渲染守卫空数组
  （TVHomeView.swift:59-60/:98-100）；iOS 首页分节（HomeView.swift:142/:391）。
- 差异：customSections **未入载荷签名**——receiver 处 TODO(G10-pairing)
  挂账（SendToTVReceiver.swift:140），归 4c-0。

## §4 批次排序与规格（新排序）

### §4.1 4c-0 通道安全与架构（首批，~600–800 行、4–5 文件）

**三件事强耦合，拆批必返工**（配对通道定 payload 形状，架构反转定传输
方向，签名一次设计）：

1. **Y1 fetchPayload 竞态**（~20 行）：`SendToTVReceiver.fetchPayload`
   （SendToTVReceiver.swift:100）现用裸 `URLSession.shared.dataTask`——
   两次 TXT 更新快速到达时旧响应可后到覆盖。改：按 endpoint 存
   URLSessionTask，新拉取先 cancel 旧任务。
2. **Y2 last-write-wins 注释**（~5 行）：多手机同时在线时载荷以最后
   写入为准——在 SendToTVService 写侧补语义注释。
3. **G10 配对码 + HMAC**（~300–400 行）：
   - 新 `Shared/Services/PairingStore.swift`：6 位配对码流程 → 共享密钥
     进 SecretStore（新 service）→ 每载荷 HMAC `sig` 字段（TVControlPayload
     + SendPayload 都带）。
   - iOS 侧：配对码展示/输入 UI（入口在 TV 节）；签名随 sendControl/
     发送条目生成；**customSections 一并入签名**（receiver:140 销账）。
   - tvOS 侧：翻 `g10PairingReady`（SettingsView.swift:425 → true，注意
     该常量在 iOS SettingsView——TV 节门控入口同步核对）；恢复
     `.font` 安装（receiver:129：文件名先过滤 `../` 再
     `TVFontStore.install`）与 `.lines` 应用（receiver:135：仅 serverID
     一致时 `TVLineSync.apply`）。
4. **listener 架构反转**（~250–350 行）：`SendToTVService.swift:257-258`
   遗留注释指定——手机侧 NWListener 后台挂起 → TV 拉不到；长期改
   **「TV 开 listener、手机主动 POST」**（含控制载荷与条目推送），配对
   码/HMAC 同设于新通道；Bonjour 发现方向对调（TV 广播、手机浏览），
   兜底语义（Emby 播放列表「来自 iPhone」）保留。

### §4.2 4c-1 TMDB 小缺口（T1–T3，~200–300 行）
- **T1** `TmdbClient.trendingWeek()`（TmdbClient.swift:80）已定义**零调用**
  → 接线：自定义栏目 kind 或轮播数据源选项加「本周热门」
  （`popular_banner_type_tip` 数据源语义）。
- **T2** iOS 首页栏目显隐排序（`home_view_pj_set_title`/`tmdb_order_tip`）
  ——排序模式直接抄 `CustomSectionsEditorView.onMove`（:66）；TV 已有
  TVSectionStore 对应物。
- **T3** 内置分类流行栏目入口：`TmdbClient.genreDiscover`（:94，4b 已接
  Resolver）→ 编辑器加「从内置分类添加」入口（电影/剧集类型两组）。

### §4.3 4c-2 批量编辑剧集 + 同步重命名源文件（X1，~500–700 行）
- `batch_episode_*` ~45 条（strings.xml 最大未消化组）：剧名/季度/集数/
  按顺序编号/TMDB 匹配测试（`batch_episode_tmdb_test`）/保存剧集信息。
- 源文件同步重命名：WebDAV/网盘/本地真实文件名改写 + 权限流程
  （`batch_episode_rename_*` 10 条：确认预览/冲突阻止/部分成功
  「成功 %1$d 个，未变化 %2$d 个，失败 %3$d 个」语义）。
- 落点：LocalLibraryService 扩展 + 新编辑器视图（iOS）；P1。

### §4.4 4c-3 天翼 + 光鸭 + Bangumi（~600–700 行）
- G12b：天翼（appKey/secret + token 刷新，失败降级只读）+ 光鸭（失效抛
  `reauthRequired` → 「重新授权」按钮，`guangya_drive` 文案）；PanCloud
  Provider 模式照抄（凭据进 SecretStore）。
- G14b：Bangumi `api.bgm.tv`（共 %d 话 / 尚未播出 / 仅动漫生效开关
  `afusekt.settings.danmakuBangumiOnly`）；依赖标题匹配质量，**可砍**。

### §4.5 4c-4 Plex（+ 可选 G13b，~600–900 行）
- G13：`PlexClient`（X-Plex-Token + `/library/sections` + metadata/play）
  + `PlexItemMapper`（ratingKey→`plex:` 前缀、MediaStreams→bitrate、
  UserData→played）；管理操作按 `plex_manage_*` 确认文案；单独一批便于
  隔离 EmbyItem 假设的回归面。
- G13b 飞牛 Emby 兼容（~100 行）可并入本批或机动批。

### §4.6 4c-5 打磨批 + 单独批
- 4c-5（~400–600 行）：P-d–h（证书弹窗/图标主题/TV 焦点复查）+ N8 投屏
  + N9 密码锁 + N10 流媒体平台壳 + X3/X4/X5/X7（搜索选项/字幕字体/
  图片代理/剧照预告，见 §4.7）。
- N4/N6/N7 作 4c-5 或后续机动填充。
- **N5 小组件单独批**：唯一动 `project.yml` 的项（新 WidgetKit target，
  读 App Group WatchHistoryStore JSON，仅 iOS target），隔离 CI 排查面。

### §4.7 新缺口 12 项（jadx-out-ultimate / jadx-out-tvpro 复核）

| # | 内容 | strings.xml 依据 | 现状 | 级别/归批 |
|---|---|---|---|---|
| X1 | 批量编辑剧集 + 同步重命名源文件 | `batch_episode_*` ~45 条 | LocalLibrary 零命中 | **P1 → 4c-2（Top1）** |
| X2 | AI 刮削（配置 AI 服务识别文件名；辅助/全局干预） | `deepseek_scraping`/`ai_scraping_model`/`assisted_intervention`/`global_intervention` | 零命中 | P2 机动 |
| X3 | 搜索展示码率/分辨率 + 同时搜索本地库 | `search_bit_with_size`/`search_pixel`/`search_with_local_library` | SearchView 无 | P2 → 4c-5 |
| X4 | 字幕字体本地添加 + 播放器/弹幕字体选择 | `add_subtitle_font`/`subtitle_font_*`/`danmu_typeface` | 仅 TV 字体下发；播放器侧无 | P2 → 4c-5 |
| X5 | 图片代理（Cloudflare/官方） | `image_proxy`/`image_proxy_cloudflare` | ImageLoader 直连 | P2 → 4c-5（URL 改写） |
| X6 | 播放器小项包（进度预览/亮度记忆/电量提示/版本记忆/快捷播放器切换/简约信息展示） | `slide_preview`/`remember_light`/`battery_tip`/`version_remember_*`/`quick_player_selection`/`simplified_playback_information_display` | 零命中（PiP 已有） | P2 → 4c-5 |
| X7 | 详情页剧照/预告片节 | `stills_show`/`stills_text`/`trailer_show`/`trailer_text` | DetailView 无 | P2 → 4c-5 |
| X8 | 详情页外部链接跳转 | `external_urls` | 零命中 | P2 机动 |
| X9 | 标签展示与管理 | `add_tag`/`enter_tag_name`/`meta_info_tag` | 详情无标签 | P2 机动 |
| X10 | 合集/包含在/附加篇 | `compilation`/`movie_collection`/`show_include`/`additional_parts`/`embedded_title` | 零命中（Emby Collections 字段可扩展） | P2 机动 |
| X11 | 同路径字幕/弹幕自动下载 | `auto_download_subtitle`/`auto_download_danmaku`/`same_path_subtitle`/`same_path_danmaku` | 零命中 | P2（与 X1 本地库增强同批评估） |
| X12 | 图标订阅（订阅源管理） | `subscription_icons`/`add_icon_subscription`/`order_icon_manager` | 零命中（订阅源 RE 不明） | P2 缓做 |

## §5 不复刻清单（累计，沿用并补充）

PLAN-PRO-GAP §5 全部沿用（MPV/EXO 双内核、Anime4K、HDR FEL、ISO/PGS、
杜比细节、Google 计费、遥测、个推、115 分享链、逐弹窗二次确认）；
本轮追加：

| 项 | 理由 |
|---|---|
| 百度/阿里网盘、Google Drive/OneDrive 直连 | Alist 生态已覆盖大半；直连 API 各自一套凭据，边际收益低 |
| SMB/ed2k/Nullbr | RE 细节不足且使用面窄；内容源协议可扩展接入点 |
| APP 语言切换 | 文案层无 Localizable 体系；中文单语与定制版定位一致 |
| 音乐服务、计划任务 | 官方服务器/RE 支撑不足，等细节再评估 |
| 烂番茄/爆米花评分源 | 无免费无键端点；两源评分已覆盖语义（并入 N2） |

## §6 codex 派发约束（每批任务都要带上）

- 零第三方依赖；Swift 5.9 保守写法（无 Swift 6 特性；嵌套 let /
  catch let / JSONSerialization 组字典等已踩坑点注意）；仅 CI
  （macos-26-intel + Xcode）编译验证。
- `Sources/Shared/**` 双平台编译；iOS-only 视图放 `Sources/iOS/`、
  tvOS-only 放 `Sources/tvOS/`；Shared 内 iOS-only API 必须
  `#if os(iOS)` / `#if canImport(UIKit)` 守卫。
- tvOS 17+ API 需 `#available` **且属性本体** `@available` 双保险。
- 持久化：App Group `group.com.attempt.afusekt` UserDefaults +
  SecretStore(Keychain)（敏感字段一律 Keychain）；新文件只落
  `Sources/**` 既有目录（新增 WidgetKit target 才动 `project.yml`）。
- async/await；跨 actor 状态走 AppState（MainActor）；文案贴
  `apktool-out/res/values/strings.xml` 原文；中文 /// 文档注释。
- 每批交付：文件清单 + CI 风险点 + tvOS 兼容性自查（grep Shared 无
  未守卫 iOS-only API）→ commit → lead 确认后推 `cloud/dev`。