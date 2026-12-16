# PLAN-PRO-GAP：iOS 实现 vs APK Pro 逆向版差距 → 可执行方案

> 基准：AfuseKt 3.4.5（Ultimate 破解 = native tier 强制最高，PRO 全解锁）
> + 4.0.1.2 TV Pro（签名恒真 + 手机授权 TV 会话）。
> 现状：`ios/` 40 个 Swift 文件约 9 900 行（Phase A/B/C + 两轮返工，HEAD≈931384e）。
> 差距台账：`ios/GAP-ANALYSIS.md` §5（R1–R11）；本文档是其可执行细化。
> 优先级原则：**日常使用（Emby 局域网播放 + iOS↔TV 配置同步）> 原版特色
> （云盘/线路/弹幕）> 打磨**。

## §1 现状摘要（iOS 已有能力）

- **导航/首页**：iOS TabView 五 tab（首页/资源库/搜索/下载/设置）；首页 = TMDB 或
  媒体服务轮播 + 继续观看（本地记录 + 服务端 Resume 合并去重 ≤30）+ 最近添加 +
  内容源分节 + Trakt 日历分节；tvOS = TVHomeView 免登录直达（定制点 3）。
- **服务器**：多服务器管理（ServerManager，App Group JSON + SecretStore/Keychain
  token，host+port+userID 去重，迁移/TV 收编）；mDNS 发现 + 手动输入；
  **多线路**（ServerLine 模型、回退链：显式选择→局域网优先→主线路→备用→原始
  host、LocalAddresses 候选、导出/导入 JSON）；Jellyfin 探测徽标；
  内容源 Alist/WebDAV/Strm（ContentSourceProvider 协议）。
- **资源库**：电影/剧分面、网格/列表切换、名称/年份排序、年份/类型筛选、
  LazyVGrid 海报墙（评分角标订阅）、季度/集数下钻。
- **播放器**（968 行）：倍速 6 档（tvOS 16 legacy 分支）、双击/长按/缩放手势、
  音轨字幕真切换（mediaSelectionGroup 回退骨架）、定时关闭、episodeQueue 连播、
  续播 seek、>95% 从头询问、PiP（降级后台音频）、截图、字幕记忆（按剧集）、
  直链模式（directStreamURL + AVURLAssetHTTPHeaderFieldsKey）。
- **详情页**（753 行）：演职员/评分/ImDb+TMDB 标识/章节/相似推荐/收藏/删除/
  选集 UI/一键获取详情（TMDB 匹配写回）/写操作四入口/在线字幕入口/弹幕导入。
- **搜索**：300ms 防抖、按类型分组、搜索历史（App Group）。**仅当前服务器**。
- **下载**：URLSession background + AppDelegate 回调 + resumeData 暂停/续传 +
  任务持久化 + DownloadView（进度/暂停/重试/取消/删除/导出）。
- **弹幕**：TimelineView+Canvas 滚动/顶部弹幕、本地导入（json/xml/Bilibili d 标签）、
  屏蔽词预处理、设置联动、tvOS 默认关。
- **第三方集成**：在线字幕（assrt 免 key/OpenSubtitles/射手，key 走 SecretStore）、
  TMDB（轮播源/搜索/一键详情）、Trakt（设备码激活 + client 设置自填、追剧日历、
  历史拉取）。
- **会员/账户**：MembershipView（权益两节 + 卡密 AFUSE-XXXX-XXXX + 恢复购买，
  本地解锁语义 = Pro 基准）；OfficialAccountService 协议 + Remote/NoLogin 实现
  （**无 UI**）；PurchaseService 协议（可换 StoreKit）。
- **设置**：九节 Form（会员/播放器/字幕/弹幕/外观/资源库/网络/服务器/关于），
  主题色 5 色 + 玻璃开关、证书忽略 host 已接入 URLSession、缓存清理。
- **PRO 开关**：FeatureFlags 五项（聚合搜索/播放器高级设置/片头片尾跳过/
  多服务版本/TV 使用权）——**后两项与"聚合搜索"在 UI 中零使用（空壳）**。

## §2 差距总表（Pro 全解锁为基准）

| # | 功能点 | 原版行为 / 出处 | iOS 现状 | 级别 |
|---|---|---|---|---|
| G1 | 官方账号 UI | 登录/注册/二步验证码/修改邮箱密码/设备管理（s86 门控依赖账号+token；`/api/auth/login`） | 协议与 Remote 实现在，无 UI；tvOS 免登录已定制 | **P0** |
| G2 | 聚合搜索 + 多服务版本 | 「%1$d 个服务有搜索结果」「将搜索根据服务拆分」「在详情展示其他服务相关资源，按码率大小排序」；PRO 开关 aggregatedSearch/multiServiceVersions | **开关空壳**；SearchView/DetailView 均单服务 | **P0** |
| G3 | 观看状态 | 「已观看/未观看/已看完」「以播放记录展示」；UserData.Played | 仅收藏切换；海报无已看/进度角标 | **P0** |
| G4 | 发送到 TV | 「扫码发送到 TV」「已发送 %1$d 个…到 TV」「发送失败。请确认手机和 TV 在同一局域网」 | 无（App Group 不跨设备，需 LAN 通道） | **P0** |
| G5 | 第三方播放器 + 地址模式 | 「使用第三方播放器」「当前播放地址模式」「原画」 | 仅内建 AVPlayer；无原画/转码选择 | P1 |
| G6 | 云同步 | 「APP 配置云同步：上传或拉取…」「云端配置删除」「资源库云端上传、拉取与自动同步（Pro）」「已同步 %1$d 个资源库，从本机移除 %2$d 个」 | 无（official server 文件接口） | P1 |
| G7 | 本地库 + NFO | 「扫描媒体库文件」「使用NFO扫描资源库」「同步重命名源文件」「便捷扫描文件」 | 无本地库概念 | P1 |
| G8 | 首页形态切换 + 轮播细配 | 「打开后首页将呈现新的样式，推荐轮播」「媒体库首页开关」「本地库首页」「轮播将不展示影视简介」「隐藏首个栏目标题」 | 仅 TMDB/媒体库轮播源二选一；无形态切换与细配 | P1 |
| G9 | 导航/启动配置 | 「APP导航配置」「启动设置：将指定媒体服务设为 APP 启动首页」 | RootTabView 固定五 tab | P1 |
| G10 | TV 增强 | 「扫描TV端二维码上传字体到TV」「TV 首页栏目」「多端线路同步需要 Pro 会员」 | TVHomeView 静态首页；无栏目配置/字体上传 | P1 |
| G11 | 日志与异常 | 「异常日志」「导出日志」「导出最近一次播放日志」 | WriteLogView 只读最近写入；无导出 | P2 |
| G12 | 云盘扩展 | 115/123/天翼/光鸭网盘（「115网盘」「光鸭云盘」+ 各自开放 API） | Alist/WebDAV/Strm 已有；四网盘缺 | P2 |
| G13 | Plex / 原生飞牛 | 「Plex服务配置」「原生飞牛 API」（独立 REST；ServerKind.plex 留了枚举位） | 无 | P2 |
| G14 | 弹幕在线源 + 番剧 | 「弹幕API」「从 %1$s 匹配到 %1$d 条弹幕」「/api/v2/bangumi」「仅动漫生效」「共%1$d话」「尚未播出」 | 仅本地导入；无在线 API/番剧日历 | P2 |
| G15 | 自定义栏目 | 「导入自定义栏目」「删除自定义栏目」「已发送 %1$d 个自定义栏目到 TV」 | 无 | P2 |
| G16 | Trakt 完善 | 「Trakt 同步：同步观看历史与播放进度」（推送）、「Trakt 历史」 | 仅拉取 + 日历；无推送/评分 | P2 |
| G17 | 外观打磨 | 「开屏动画」「应用图标」「主题视频」「主题曲」「共享元素动画」「二次确认」「图标主题」 | 主题色/玻璃已有；开屏/备用图标/转场/主题视频缺 | P2 |
| G18 | 库管理自动化 | 「刷新元数据」「扫描媒体库」「已为 %1$d 个文件夹安排后台刷新」「差异删除」 | 仅单条目写操作；无库级刷新/后台队列 | P2 |

已知偏差（不修，记录在案）：会员页本地解锁（Pro 基准的合理映射）；Trakt
client_id/secret 用户自填（公开仓库不放别人 OAuth 应用）；Google Play 计费 →
StoreKit 接入点保留在 PurchaseService 协议。

## §3 P0/P1 实现细节

### G1 官方账号 UI（P0）
- 文件：新增 `Sources/iOS/AccountView.swift`；修改 `Sources/Shared/UI/SettingsView.swift`
  （会员节加「官方账号」入口与状态行）、`Shared/Network/OfficialAccountService.swift`
  （补 register/2FA/设备接口若缺）、`Shared/App/AppState.swift`（accountState 注入）。
- 模型：`OfficialAccountState { email, token?, twoFARequired, devices[] }`；
  token 走 SecretStore（service `afusekt.official.account`）。
- 端点：attemptd.work `/api/auth/login`（已有）+ 注册/2FA/设备列表（Retrofit 形状
  参照 REVERSE-ENGINEERING §3；服务器无对应端点则隐藏该行并注释）。
- UI：登录表单（邮箱/密码/二步验证码）→ 状态卡（已登录：邮箱+设备数+退出）；
  tvOS 不做入口（RootView `#if os(tvOS)` 维持 NoLogin）。
- 验收：登录/退出持久化（杀进程重进仍登录）；未登录不阻塞任何媒体功能；
  tvOS 行为零变化。

### G2 聚合搜索 + 多服务版本（P0，兑现两个空壳 PRO 开关）
- 文件：修改 `Sources/iOS/SearchView.swift`（结果按服务分组）、
  `Shared/UI/DetailView.swift`（新增「其他版本」节）、
  `Shared/Network/EmbyClient.swift`（fetchSearchResults 已够用；补 Bitrate 解析）、
  `Shared/Network/EmbyModels.swift`（EmbyItem 加 `bitrate`/`container`，来自
  MediaStreams[].Bitrate/Container）。
- 行为：`flags.aggregatedSearch` 开 → SearchView 对 ServerManager.servers 并行
  fetchSearchResults（TaskGroup，单服务失败不拖垮整体），分节展示 + 头
  「%d 个服务有搜索结果」（strings.xml 原文）；关 → 维持当前服务单列。
  详情页 `flags.multiServiceVersions` 开 → 「其他版本」节：同名（或同
  ProviderIds）跨服务搜索，按 bitrate 降序，行内显示 服务名·码率·容器，
  点击跳转对应服务详情（navigationDestination 带 serverID）。
- tvOS：Shared 改动双端可用（List 分节/导航）；TVHomeView 不动。
- 验收：≥2 服务器时搜索出现分组与计数头；详情出现版本节且排序正确；
  单服务器/开关关 = 现状；两开关在设置页可切换并即时生效。

### G3 观看状态（P0）
- 文件：修改 `Shared/Network/EmbyClient.swift`（markPlayed/unmarkPlayed：
  `POST|DELETE emby/Users/{u}/PlayedItems/{id}`）、`Shared/UI/DetailView.swift`
  （「标记已看/未看」按钮 + 状态徽标）、`Shared/UI/ImageLoader.swift` 的
  PosterCell（已看角标 checkmark.circle.fill、在播进度条底部叠加）、
  `Shared/UI/LibraryView.swift`（长按菜单/上下文：标记已看、以播放记录展示过滤）。
- 模型：EmbyItem 解析 `userData.played/playbackPositionTicks`（已有部分）。
- tvOS：共用（TVHomeView 海报墙同样吃 PosterCell 角标）。
- 验收：标记后角标出现且杀进程保留（服务端 UserData）；筛选「未观看」生效；
  WriteBridge 记录一次写入日志。

### G4 发送到 TV（P0，iOS↔TV 定制核心的另一半）
- 文件：新增 `Shared/Services/SendToTVService.swift`；修改
  `Shared/UI/DetailView.swift`（「发送到 TV」按钮）、`tvOS/TVHomeView.swift`
  （接收展示 + 提示）、`Shared/Network/LANDiscovery.swift`（复用 mDNS 类型常量）。
- 通道设计（App Group 不跨设备）：iOS 侧 `NWListener` 广播
  `_afusekt-send._tcp`，TXT 携带 pending 条目数；tvOS 侧 `NWBrowser` 发现后
  HTTP GET 条目 JSON（iOS 端点返回 {items:[…]}）。兜底：LAN 不通时写
  Emby 播放列表「来自 iPhone」并提示。
- 模型：`SendPayload { itemID, name, artworkURL, sentAt }`（≤20 条，FIFO）。
- tvOS 处理：TVHomeView 顶部「来自手机」横排（接收即显示，点按进详情）。
- 验收：同局域网 iPhone→Apple TV 发送后 TV 首页 3s 内出现；跨网段给出
  「请确认同一局域网」提示（strings.xml 原文语义）；WriteBridge 记录。

### G5 第三方播放器 + 地址模式（P1）
- 文件：修改 `Shared/Core/AppSettings.swift`（preferredPlayer: embedded/vlc/infuse/
  system；streamMode: original/transcode）、`Shared/UI/PlayerView.swift`
  （external 模式：ShareLink/openURL 内建 streaming URL 交给 VLC/Infuse；
  地址模式切换：original = `Videos/{id}/stream?static=true`，transcode = HLS）、
  `Shared/UI/SettingsView.swift`（播放器节两行 Picker）。
- 验收：外部播放器模式点播放弹出分享表且 URL 可直接播；原画模式在大文件
  不转码（服务器直出）；选择持久化。

### G6 云同步（P1）
- 文件：新增 `Shared/Services/CloudSyncService.swift`；修改
  `Shared/Services/ServerManager.swift`（导出/导入快照）、`Shared/Core/AppSettings.swift`
  （导出/导入 JSON）、`Shared/UI/SettingsView.swift`（网络节「云同步」分节：
  上传/拉取/删除 + 上次同步时间）。
- 端点：official server 文件接口（`/api/v1/file/list?limit=100&page=`、
  upload/download_info，AesCryptNative 签名头 X-Timestamp/X-Nonce/X-Signature
  复用 AesCryptNative 既有 native 校验——iOS 无 native，签名头可缺省并注释）。
- 语义：配置云同步 = AppSettings+服务器列表（含线路，token 不进云端只进
  Keychain 说明文案）；资源库云同步 = Pro 门控（tvUsageRights 类比）；
  「⚠️ 更改邮箱全部失效」文案放确认弹窗。
- 验收：两设备（同账号）上传→拉取后配置一致；未登录隐藏分节；删除云端有确认。

### G7 本地库 + NFO（P1）
- 文件：新增 `Sources/iOS/LocalLibraryManager.swift`（security-scoped bookmark +
  扫描 + NFO XMLParser）、`Sources/iOS/LocalLibraryView.swift`（浏览/播放）、
  `Shared/UI/LibraryView.swift`（「本地」分面入口）；修改
  `Shared/Core/AppSettings.swift`（NFO 开关、扫描路径）。
- 行为：选目录（fileImporter 书签）→ 扫视频文件 + 同名 .nfo → LocalItem
  {title, year, nfo 字段}；播放走 fileURL（AVPlayer 本地）；「同步重命名」
  匹配 Emby 条目时写回 updateMetadata（无匹配仅本地）。
- tvOS：不做（LocalLibraryView 在 iOS 目录）；LibraryView 分面入口守卫。
- 验收：扫描 100+ 文件不卡主线程；NFO 标题/年份/剧情展示；杀进程书签恢复。

### G8 首页形态切换 + 轮播细配（P1）
- 文件：修改 `Sources/iOS/HomeView.swift`（homeMode: carousel/mediaLibrary/
  localLibrary 三态 + 各态数据源）、`Shared/Core/AppSettings.swift`
  （homeMode、轮播简介显隐、首栏标题隐藏、轮播清晰度）、`Shared/UI/SettingsView.swift`
  （首页节）。
- 行为：媒体库首页 = 按资源库分类的横排（fetchItems 分面）；本地库首页 =
  播放记录展示（WatchHistoryStore，需 G7 或退化最近播放）；轮播细配即时生效。
- 验收：三态切换持久化；「关闭后轮播将不展示影视简介」语义一致。

### G9 导航/启动配置（P1）
- 文件：修改 `Sources/iOS/RootTabView.swift`（tab 显隐/排序读配置）、
  `Shared/Core/AppSettings.swift`（visibleTabs/order、launchDestination）、
  `Shared/UI/SettingsView.swift`（通用节两行）。
- 验收：隐藏「下载」后 tab 消失且设置入口仍可进；启动首页设置杀进程生效。

### G10 TV 增强（P1）
- 文件：修改 `tvOS/TVHomeView.swift`（栏目配置读取 + 字体列表展示）、
  `Shared/Services/ServerManager.swift`（TV 栏目/字体配置经 App Group——
  同设备 iPad↔TV 场景）+ G4 的 LAN 通道（跨设备下发栏目/字体 URL）；
  `Shared/UI/SettingsView.swift`（TV 节：栏目开关、字体上传入口）。
- 行为：「多端线路同步需要 Pro 会员」→ 线路同步进 G4 通道且 Pro 门控；
  字体上传 = URL 下发（tvOS 加载展示，接入点注释）。
- 验收：TV 首页栏目随配置增删；未开 Pro 时线路同步按钮带锁提示。

## §3.5 P2 要点

- **G11 日志**：WriteLogView 加 ShareLink 导出 + 异常日志分节（crash 级记录）。
- **G12 云盘**：115/123/天翼/光鸭各一个 ContentSourceProvider（开放 API +
  SecretStore token）；115 推荐 Alist/webdav 中转文案照抄 strings.xml。
- **G13 Plex/飞牛**：PlexClient（X-Plex-Token、/library/sections、metadata/
  play 地址）+ ServerKind.plex 实装；飞牛 API 同构接入。
- **G14 弹幕在线 + 番剧**：弹幕 API URL 模板设置（itemID/集数占位符）；
  Bangumi `/api/v2/bangumi` 番剧日历（「仅动漫生效」开关，共 %d 话/尚未播出）。
- **G15 自定义栏目**：栏目模型 + 导入/导出 JSON + 发送 TV（G4 通道）+ 首页分节。
- **G16 Trakt**：`/sync/history` 推送 + 评分（likes）+ 互斥语义强制。
- **G17 外观**：开屏动画（logo 渐隐）、CFBundleAlternateIcons 2–3 图标、
  matchedGeometryEffect（资源库→详情转场）、主题视频（首页背景 AVPlayerLayer，
  Pro 门控）、二次确认总开关。
- **G18 库管理**：库级刷新元数据/扫描、差异删除（确认文案照抄）、后台刷新
  队列（进度「已为 %d 个文件夹安排后台刷新」）。

## §4 执行批次（每批一个 codex 任务）

| 批次 | 内容 | 依赖 | 预估 |
|---|---|---|---|
| **batch 1（P0）** | G2 聚合搜索/多服务版本 → G3 观看状态 → G1 账号 UI → G4 发送到 TV | 无（全部建立在现有 ServerManager/EmbyClient/WriteBridge 上） | ~2 500–3 500 行 |
| **batch 2（P1 上半）** | G5 播放器模式 → G8 首页形态 → G9 导航配置 → G6 云同步 | G6 依赖 G1（账号）；G8 本地库首页依赖 G7 可退化 | ~2 000–3 000 行 |
| **batch 3（P1 下半 + P2 精选）** | G7 本地库 NFO → G10 TV 增强 → G11 日志 → G17 外观（转场/开屏/图标） | G10 依赖 G4 通道；G7 独立 | ~2 500 行 |
| batch 4（P2 余量，可选） | G12 云盘四家 → G13 Plex/飞牛 → G14 弹幕在线/番剧 → G15 栏目 → G16 Trakt → G18 库管理 | G12/13 独立；G15 依赖 G4 | 按需拆分 |

批次内顺序即依赖安全序；每批完成 = commit + push + CI 验证（红则修）再进下一批。
batch 1 先做 G2 的理由：它是**唯一已声明却空壳的 PRO 开关**（设置页看得见、
点了没效果，Pro 基准下最刺眼的不一致），且改动集中在 SearchView/DetailView，
风险最低、收益最直接。

## §5 不复刻清单及理由

| 项 | 理由 |
|---|---|
| MPV/EXO 双内核、mpv.conf、GPU Next、远程控制 | AVPlayer 单内核；「第三方播放器打开」（G5）即原版逃生舱的 iOS 等价物 |
| Anime4K 实时动漫超分 | 视频滤镜管线 AVPlayer 不可用 |
| HDR FEL/MEL 增强层合成、HDR 优先/SDR 优先 | 依赖 MPV 映射；AVPlayer 在支持设备直出 DV/HDR，设置项语义并入 G5 地址模式说明 |
| 蓝光/DVD ISO 主标题、蓝光 PGS 字幕 | 无 ISO 挂载；PGS 由服务器转码字幕轨覆盖（G3 字幕链路） |
| EXO 播放器增强（杜比视界兼容解码细节） | 同上，平台差异注释说明 |
| Google Play 计费/会员同步 | PurchaseService 协议留 StoreKit 接入点；当前本地解锁 = Pro 基准映射 |
| Firebase/MLKit Firelog/OpenTelemetry/AD_ID 遥测 | 定制点 2 整体移除（NullTelemetry） |
| 个推唤醒/厂商推送 | 无 iOS 对应需求 |
| 115 分享链接直读 | 小众；G12 若做 115 走开放 API 而非分享链 |
| 二次确认逐弹窗 | 并入 G17 总开关 + 现有 destructive 确认 |

## §6 codex 实施约束（写进每批任务）

- 无本地 Xcode，编译只经 CI（macos-15 + Xcode 26.3）；Swift 5.9 保守写法
  （无 Swift 6 特性；嵌套 let 模式、catch let 之类已踩过的坑注意）。
- `Sources/Shared/**` 双平台编译；iOS-only 放 `Sources/iOS/`、tvOS-only 放
  `Sources/tvOS/`；tvOS 17+ API 需 `#available` **且属性本体** `@available`。
- 无第三方依赖；App Group 持久化，密钥一律 SecretStore/Keychain
  （`$(AppIdentifierPrefix)group.com.attempt.afusekt`）。
- 文案贴近 `apktool-out/res/values/strings.xml` 原文；中文 /// 文档注释。
- 每批：grep 自查（Shared 无未守卫 iOS-only API）→ commit（不 push，主会话
  确认后推）→ 输出文件清单 + CI 风险点 + tvOS 兼容性自查。