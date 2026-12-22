# PLAN-BATCH4：P2 余量实现方案（G12–G16、G18）

> 上游：`ios/PLAN-PRO-GAP.md` §3.5/§4、`ios/GAP-ANALYSIS.md` §5。
> batch1–3（G1–G11、G17）已实现，CI 验证中（run 49894964737）。
> 本文档是 batch4 的可执行细化：每项给现状 / 目标行为 / 实现规格 / 结论。
> 规格约束沿用 PLAN-PRO-GAP §6：零第三方依赖；Swift 5.9 保守写法（CI -only
> 编译验证）；iOS 16+ / tvOS 16+（tvOS 17+ API 需 `#available` + 属性级
> `@available` 双保险）；新文件只进 `Sources/Shared/**`（iOS-only 用
> `#if os(iOS)`）、`Sources/iOS/`、`Sources/tvOS/`；持久化 App Group
> UserDefaults + SecretStore(Keychain)；async/await；文案贴 strings.xml。

## §1 现状锚点（写规格前的既有设施）

| 设施 | 位置 | batch4 关联 |
|---|---|---|
| ContentSourceProvider 协议 + AList/WebDAV 实现 + ContentSourceManager（敏感字段转 SecretStore service `afusekt.content.source`，迁移键 `afusekt.content.sources.migrated`） | `Shared/Services/ContentSourceProvider.swift`（515 行）、`Shared/UI/ContentSourceBrowserView.swift` | G12 扩展点 |
| ServerKind 枚举 **已留 `.plex` 位**（emby/jellyfin/plex，含 displayName/systemImage），但无 PlexClient | `Shared/Network/EmbyModels.swift:150-173` | G13 |
| EmbyProviderIds（imdb/tmdb/tvdb，`displayLine`） | `Shared/Network/EmbyModels.swift:384` | G16 推送 ID 来源 |
| EmbyClient：updateMetadata / deleteItem / fetchItems / setFavorite / reportPlayback* / savePlaylist | `Shared/Network/EmbyClient.swift`（605 行） | G18、G16 |
| TraktClient：设备码激活、`history(limit:)`、`calendar()`、`authedGet`/`post` 私有骨架 | `Shared/Services/TraktClient.swift`（210 行） | G16 |
| DanmakuStore：App Group JSON 按 itemID 一份；`parse(data:)` 已支持裸数组 / `{comments:[]}` / Bilibili `<d>` XML；renderLimit 200 | `Shared/UI/DanmakuOverlay.swift`（176 行） | G14 复用解析 |
| 弹幕设置节（总开关/速度/大小/透明度/屏蔽词）+ DetailView「导入弹幕文件」 | `Shared/UI/SettingsView.swift:508`、`Shared/UI/DetailView.swift:467` | G14 入口 |
| TVSectionStore（registry: phone/local/library，显隐+排序）+ TVControlPayload（visibleSections/font/lines）+ SendToTVHost（NWListener payload.json + sendControl） | `Shared/Services/SendToTVService.swift`（341 行） | G15 扩展点 |
| AppSettings 键空间 `afusekt.settings.*`（含 traktClientID/Secret、traktAccessToken、traktCalendarEnabled）+ exportSettingsSnapshot/importSettingsSnapshot | `Shared/Core/AppSettings.swift`（751 行） | G14/G16 新键 |
| LibraryView 分面网格 + 长按/上下文（G3 已加标记已看） | `Shared/UI/LibraryView.swift` | G18 入口 |
| strings.xml 相关原文：drive_115/pan_123/drive_189/guangya_drive、alist_dialog_tips（115 推荐 Alist webdav）、plex_config_view、plex_manage_*（删除/刷新/扫描确认文案）、fn_media/fn_native_api、danmaku_api(+tip)、danmu_search_row_episodes「共%1$d话」、media_filter_unaired_episode「尚未播出」、only_for_anim「仅动漫生效」、tmdb_custom_add/delete/import、tmdb_send_to_tv_success/empty、tmdb_home_reset_confirm、vip_feature_sync_trakt、refresh_meta_info「刷新元数据」、scan_library「扫描媒体库文件」、folder_refresh_*（含 folder_refresh_limit「同时刷新过多文件夹容易触发网盘风控」）、sync_mode_tip（差异删除语义）、aggregate_history_navigation_tip（与 Trakt 日历互斥） | `apktool-out/res/values/strings.xml` | 全部 |

## §2 逐项规格

### G12 云盘扩展（115 / 123 / 天翼 / 光鸭）—— 结论：**做（115+123 先行，天翼/光鸭缓做）**

**现状**：`ContentSourceKind` 只有 `.alist`/`.webdav`（ContentSourceProvider.swift:9-19）；
ContentSourceConfig 敏感字段（token/username/password）走 SecretStore；
ContentSourceBrowserView 已能浏览 + fileURL 播放 + `.strm` 直读。
四网盘缺；strings.xml 已给文案位（drive_115、pan_123、drive_189、guangya_drive）。

**目标行为（对照 Android）**：服务器/内容源配置页新增四种网盘类型，各自
登录态持久化、目录浏览、文件直链播放；115 走开放 API（**不做分享链接直读**，
§5 已排除），并在类型选择处照抄 `alist_dialog_tips` 提示「如果是115资源推荐
使用 Alist 中的 webdav 服务…」；光鸭有登录态失效文案（「光鸭登录状态已失效，
请重新授权」→ REVERSE-ENGINEERING §127 附近），需要重新授权入口。

**实现规格**：
- 修改 `Shared/Services/ContentSourceProvider.swift`：
  - `ContentSourceKind` 增 `.pan115`/`.pan123`/`.pan189`/`.guangya` 四 case
    + displayName（照抄 strings.xml）；`ContentSourceConfig` 增可选
    `cookie`/`appId`/`appKey`/`refreshToken` 字段（**不进 CodingKeys**，
    同现有敏感字段模式 → ContentSourceManager 转 SecretStore）。
  - 新 provider struct：`Pan115Provider`（Cookie/`X-115-Device` 头；
    `?ct=directory&fid=` 列目录；`?ct=file&fid=` 取下载地址）、
    `Pan123Provider`（开放 API：`/xpan/file/list` + Bearer token；
    签名 URL 直链）、`Pan189Provider`（天翼 openapi，appKey/appSecret +
    OAuth token 刷新）、`GuangyaProvider`（授权 token，失效时抛专用错误
    `ContentSourceError.reauthRequired` 供 UI 引导）。
  - 四者均实现 `listChildren`/`fileURL`/`playbackHeaders`；路径编码复用
    `percentEncodedPathSegments`。
- 修改 `Shared/UI/ContentSourceEditorView.swift`：类型 Picker 加四项；
  按 kind 显示对应凭据输入（115=Cookie 粘贴框；123=token；天翼=appKey/secret；
  光鸭=授权按钮/粘贴）；光鸭失效错误 → 「重新授权」按钮 + 文案。
- 修改 `Shared/UI/SettingsView.swift` 或服务器节：无（内容源入口已在）。
- tvOS：ContentSourceBrowserView 是 Shared，自动可用；无额外工作。
- 边界：115 空目录/超大目录分页（首版取前 200 + 「加载更多」按钮）；
  123 签名 URL 过期（>25min 重新取）；天翼 token 刷新失败降级只读；
  网盘风控（folder_refresh_limit 语义）→ 列表失败给友好错误而非崩溃。
- 工作量：四家全做 ~900–1 200 行；**先做 115+123（~500–700 行）**，
  天翼/光鸭各 ~200 行后置。

### G13 Plex / 原生飞牛 —— 结论：**Plex 缓做；飞牛走 Emby 兼容（近零成本）**

**现状**：`ServerKind.plex` 枚举位已留（EmbyModels.swift:150）但零 client；
EmbyClient 全部走 Emby/Jellyfin REST。strings.xml 有完整 Plex 文案组
（plex_config_view、plex_manage_delete_confirm/refresh_confirm/scan_confirm、
plex_library_source_missing、plex_watchlist_account_missing）与
fn_media「飞牛影视」/fn_native_api「原生飞牛 API」。

**目标行为**：服务器配置可选 Plex（token 登录、媒体库列表、条目详情、
播放）；飞牛影视作为媒体服务接入。

**实现规格**：
- **飞牛（先做，~100 行）**：fnOS 自带 Emby 兼容 API（`/emby` 路径），
  现有 EmbyClient + `kind: .emby` 即可覆盖；只需 ServerSetupView 的类型
  提示加「飞牛影视（Emby 兼容）」说明 + ServerKind 不动（或加 `.fnos`
  别名 case 仅影响徽标文案）。原生飞牛 API（fn_native_api）RE 细节不足，
  **缓做**。
- **Plex（缓做，~600–800 行）**：新 `Shared/Network/PlexClient.swift`
  （X-Plex-Token 头；`/library/sections` 列库；`/library/sections/{id}/all`
  列条目；`/metadata/{ratingKey}` 详情；播放地址 =
  `/player/transcode` 或直链 + `X-Plex-Container` 头）。核心难点是
  **映射层**：Plex metadata → 复用 EmbyItem 的适配器
  （`PlexItemMapper`：ratingKey→id 前缀 `plex:`、MediaStreams→bitrate、
  UserData→played 比例），否则 PlayerView/DetailView/PosterCell 全要分叉。
  管理操作（删除/刷新/扫描）按 plex_manage_* 文案做确认弹窗。
  ServerSetupView 加 Plex 表单（host/port/token）；tvOS 免登录逻辑不受影响。
- 缓做理由：Plex 用户占比低、映射层回归面大（详情页 753 行 + 播放器
  968 行都吃 EmbyItem 假设）；batch1–3 刚稳，宜先落低风险项。

### G14 弹幕在线 API + Bangumi —— 结论：**做（在线 API 先做，Bangumi 缓做）**

**现状**：仅本地导入（DetailView「导入弹幕文件」→ DanmakuStore.parse，
已支持 JSON + Bilibili XML）；设置节有弹幕参数但无 API 源；
strings.xml：danmaku_api「弹幕API」、danmaku_api_tip「点击添加自定义弹幕
API…优先级为第一个，可长按修改排序」、danmu_search_row_episodes「共%1$d话」、
only_for_anim「仅动漫生效」、media_filter_unaired_episode「尚未播出」。

**目标行为**：设置里可维护多条弹幕 API URL 模板（占位符），播放时按
优先级请求并解析弹幕（成功文案「从 %1$s 匹配到 %1$d 条弹幕」）；
Bangumi 番剧集成（集数/播出状态，仅动漫生效开关）。

**实现规格**：
- 新 `Shared/Services/DanmakuAPIService.swift`：
  - URL 模板存 AppSettings 键 `afusekt.settings.danmakuAPIs`（JSON 数组
    `[{name, urlTemplate}]`，占位符 `{name}`/`{episode}`/`{id}`）；
    排序 = 数组序（「优先级为第一个」）。
  - `fetch(item:title:episode:) async throws -> [DanmakuComment]`：按序请求，
    第一个成功即返回；解析复用 `DanmakuStore.parse(data:)`（零新解析代码）。
  - 结果缓存进 DanmakuStore（加 `source` 标记字段可选，避免覆盖本地导入
    → 合并策略：在线结果存独立键 `afusekt.danmaku.online.{itemID}`，
    播放器优先在线、回落本地）。
- 修改 `Shared/UI/SettingsView.swift` 弹幕节：「弹幕 API」行 → 新
  `Shared/UI/DanmakuAPIEditorView.swift`（Shared，双端可用；添加/删除/
  长按排序，照 danmaku_api_tip 文案）。
- 修改 `Shared/UI/PlayerView.swift`：弹幕层数据源改为
  在线→本地合并；失败静默（不打断播放）；成功 toast 文案照抄。
- **Bangumi（缓做，~250 行）**：新 `Shared/Services/BangumiClient.swift`
  （`api.bgm.tv` 搜索 + subject 详情；集数「共%1$d话」、周更日程、
  「尚未播出」过滤）；开关 `only_for_anim` 存
  `afusekt.settings.danmakuBangumiOnly`。缓做理由：依赖标题匹配质量，
  在线 API 已覆盖主要弹幕场景；Bangumi 是锦上添花。
- tvOS：弹幕默认关（现有逻辑）；API 编辑器 Shared 自动可用。
- 边界：API 超时 8s；模板缺占位符时原样请求；弹幕 >200 条截断提示
  （renderLimit 已有）；空结果不写缓存。

### G15 自定义栏目 —— 结论：**做（iOS 编辑器 + TV 下发，一次做完）**

**现状**：TVSectionStore 管 TV 首页**显隐/排序**（G10，registry 固定三项）；
G15 是 **TMDB/内容源自定义栏目**（增删/导入/发送到 TV），strings.xml：
tmdb_custom_add「新增自定义栏目」、tmdb_custom_delete、tmdb_custom_import
(+success「已导入 %1$d 个自定义栏目」)、tmdb_send_to_tv_success
「已发送 %1$d 个自定义栏目到 TV」、tmdb_send_to_tv_empty「请先添加自定义
栏目，再发送到 TV。」、tmdb_home_reset_confirm「确定恢复默认栏目和顺序吗？
…此操作无法撤销。」。

**目标行为**：用户在首页栏目管理里增删自定义栏目（TMDB 类型/流行/榜单/
自定义列表），排序、导入导出 JSON、一键发送到 TV；TV 首页按栏目渲染。

**实现规格**：
- 新 `Shared/Services/CustomSectionStore.swift`：
  - `CustomSection { id, title, kind(.tmdbTrending/.tmdbPopular/
    .tmdbGenre(params)/.contentSource(path)), order }`；App Group JSON
    键 `afusekt.custom.sections`；增删/排序/重置（reset_confirm 文案）/
    导入导出（Codable JSON，fileImporter/fileExporter 仅 iOS——用
    `#if os(iOS)` 守卫，tvOS 只读）。
  - 数据获取：复用 TmdbClient（轮播/榜单已有）与 ContentSourceProvider
    （path 列表）；栏目 = 现成 provider 调用的壳。
- 新 `Sources/iOS/CustomSectionsEditorView.swift`：列表 + 编辑 sheet +
  导入/导出 + 「发送到 TV」按钮（空列表时 toast tmdb_send_to_tv_empty）。
- 修改 `Sources/iOS/HomeView.swift`：栏目区改为读 CustomSectionStore
  渲染（与现有 TMDB/媒体库分节共存：自定义栏目优先，默认空 = 现状不变）。
- 修改 `Shared/Services/SendToTVService.swift`：`TVControlPayload` 增
  `customSections: [CustomSectionDTO]?` 字段；SendToTVHost.sendControl
  复用；tvOS `TVHomeView.swift` 增「自定义栏目」分节（按 DTO 渲染，
  tvOS 17+ Menu 注意双保险规则）。
- 修改 `Shared/UI/SettingsView.swift`（或首页节）：「栏目管理」入口。
- 边界：导入 JSON 校验失败逐条报错；重复 title 允许（按 id 区分）；
  跨设备发送时 tvOS 侧无 TmdbClient key 降级隐藏（栏目数据由 iOS 预取
  图片 URL 随 payload 下发，tvOS 直接 ImageLoader 加载——避免 TV 端
  二次取数）。
- 工作量：~700–900 行。**依赖 G4 通道（已有）**，无阻塞。

### G16 Trakt 推送 / 评分 —— 结论：**做（本批性价比最高）**

**现状**：TraktClient 有设备码登录 + history 拉取 + calendar 拉取 +
`authedGet`/`post` 骨架；EmbyProviderIds 有 imdb/tmdb/tvdb；
strings.xml：vip_feature_sync_trakt「Trakt 同步：同步观看历史与播放
进度。」、aggregate_history_navigation_tip（与 Trakt 日历互斥）、
trakt_history「Trakt 历史」。缺口 = 推送与评分。

**目标行为**：播放停止/标记已看时可推送到 Trakt（history）；详情页可
评分（同步到 Trakt ratings/likes）；设置开关控制；与 Trakt 日历分节
互斥语义说明照抄。

**实现规格**：
- 修改 `Shared/Services/TraktClient.swift`：
  - `pushHistory(item: EmbyItem, episode: EmbyEpisode? = nil)`：
    `POST /sync/history`，body 按 ProviderIds 组
    `{movies:[{ids:{tmdb|imdb}}]}` 或 `{episodes:[{ids,season,episode}]}`；
    无 ProviderIds 时用搜索匹配（Trakt `/search` 端点）兜底，失败静默。
  - `pushRating(externalID:, rating: Int)`：`POST /sync/ratings`
    （1–10；或 likes 端点——选 ratings，语义更贴近「评分」）。
  - 复用 `post(urlString:body:)`（注意现有实现 body 是 `[String:String]`，
    需泛化为 `Encodable` 或加一个 `[String:AnyCodable]` 变体——**踩坑点：
    Swift 5.9 下 JSONSerialization 组字典最稳**）。
- 修改 `Shared/UI/DetailView.swift`：写操作节增「推送到 Trakt」「Trakt
  评分」（评分弹层 1–10 星/数字）；推送成功/失败 WriteBridge 记一条。
- 修改 `Shared/Core/AppSettings.swift`：键 `afusekt.settings.traktSyncEnabled`
  （默认开）+ `traktRatingSyncEnabled`；`Shared/UI/SettingsView.swift`
  Trakt 节加两行 + 互斥 tip 文案。
- 触发点：PlayerView reportPlaybackStopped 处（progress > 80% 才推，
  避免误推）——用 `#if` 不需要，纯 Shared。
- tvOS：DetailView 共用自动可用；评分交互注意 focus 引擎（现有详情页
  tvOS 分支模式照抄）。
- 边界：未登录 Trakt → 按钮置灰 + 「需要登录」提示（照
  trakt_calendar_login_required_hint 风格）；重复推送幂等（Trakt 服务端
  去重）；episode 需要 season/episode 号（EmbyItem.SeriesName 解析已有）。
- 工作量：~350–450 行。

### G18 库级刷新 —— 结论：**做**

**现状**：EmbyClient 有单条目 updateMetadata/deleteItem/uploadImage；
无库级操作。strings.xml：refresh_meta_info「刷新元数据」、
scan_library「扫描媒体库文件」、folder_refresh_queued「「%1$s」已加入后台
刷新队列」、folder_refresh_batch_queued「已为 %1$d 个文件夹安排后台刷新」、
folder_refresh_limit「同时刷新过多文件夹容易触发网盘风控，每次最多选择
%1$d 个。」、sync_mode_tip（差异删除语义长文案）。

**目标行为**：资源库页对库/文件夹触发「刷新元数据」或「扫描媒体库文件」
（含差异删除模式选择），进入后台队列并显示进度 toast；批量选择有上限。

**实现规格**：
- 修改 `Shared/Network/EmbyClient.swift`：
  - `refreshItem(itemID: String, mode: RefreshMode)`：
    `POST emby/Items/{id}/Refresh`，query `Recursive=true` +
    `MetadataRefreshMode={Rescan|FullRefresh}`；
    `RefreshMode { metadata, rescan, fullRefresh, diffDelete }`
    （diffDelete = sync_mode_tip 语义：拉全量对比删除）。
  - `scanLibrary(libraryID:)`：`POST emby/Library/VirtualFolders/{name}/
    Refresh?RefreshType=Rescan`（或 Items/{id}/Refresh 变体，实现时按
    实际可用端点二选一，注释说明）。
- 新 `Shared/Services/LibraryRefreshQueue.swift`（NSObject ObservableObject，
  同 DownloadManager 模式）：串行队列（并发 1，防风控），任务
  `{libraryName, itemID, mode}`；入队 toast folder_refresh_queued；
  批量入队 folder_refresh_batch_queued；上限常量 `maxBatch = 10`
  （folder_refresh_limit 文案 %1$d = 10）；失败 folder_refresh_failed；
  完成 folder_refresh_finished。进度经 `@Published` 暴露。
- 修改 `Shared/UI/LibraryView.swift`：库根条目长按/工具栏菜单 →
  「刷新元数据」「扫描媒体库文件」（→ 模式 Picker sheet：完整/差异删除，
  tip 文案照抄 sync_mode_tip）；队列状态角标（进行中 N 个）。
- 修改 `Shared/UI/DetailView.swift`：文件夹条目写操作节加同样两行
  （单文件夹刷新）。
- tvOS：LibraryView/DetailView 共用；菜单用现有 tvOS 分支模式。
- 云盘文件夹刷新：ContentSourceBrowserView 的「刷新」按钮 → 重新
  listChildren + 计数 toast（复用同一队列，provider 版任务）。
- 边界：刷新期间重复入队去重（同 itemID+mode 覆盖）；杀进程队列丢失
  可接受（不持久化，注释说明）；Emby 端点 404（旧服务器）→ 提示降级。
- 工作量：~450–600 行。

## §3 子批次排序与工作量

| 子批 | 内容 | 行数估计 | 理由 |
|---|---|---|---|
| **4a** | G16 Trakt 推送/评分 → G18 库级刷新 → G14 在线弹幕 API | ~1 200–1 500 | 全部复用现有服务/解析/队列模式，零新架构，风险最低；G16 是已声明 VIP 功能文案的兑现 |
| **4b** | G12 云盘 115+123 → G15 自定义栏目 | ~1 200–1 600 | G12 有外部 API 不确定性；G15 动 HomeView/TVHomeView 渲染面，需 4a 稳后再上 |
| **4c（可选）** | G12 天翼+光鸭 → G13 Plex 映射层 → G14 Bangumi | ~1 000–1 300 | 全部缓做项的收口；Plex 映射层回归面最大，单独一批便于隔离风险 |

依赖：4b 的 G15 依赖 G4 通道（已有）；4c 的 Plex 依赖 ServerSetupView
（4a/4b 不动它则无冲突）。每子批 = commit + push + CI 绿再进下一批
（沿用 batch1–3 节奏）。

## §4 建议缓做清单及理由

| 项 | 结论 | 理由 |
|---|---|---|
| G13 飞牛**原生 API**（fn_native_api） | 缓做 | fnOS Emby 兼容路径已覆盖日常；原生 API RE 细节不足，收益低 |
| G13 Plex | 缓做（4c） | 用户占比低；EmbyItem 映射层回归面大（详情页+播放器共 ~1 700 行的假设） |
| G12 天翼 / 光鸭 | 缓做（4c） | 使用面窄；光鸭有登录态失效二次授权流程，文案已备但交互成本不低；115 已有「推荐 Alist webdav」官方提示兜底 |
| G14 Bangumi 集成 | 缓做（4c） | 在线弹幕 API 已覆盖主场景；Bangumi 依赖标题匹配质量，失败率不可控 |
| G12 115 分享链接直读 | 不做 | PLAN-PRO-GAP §5 已排除（小众；开放 API 路径已覆盖） |
| G15 TV 端栏目编辑 | 不做 | TV 端定位消费（接收下发）；编辑留在 iOS，符合「iOS 手机端优先」定制点 |
| G18 队列持久化 | 不做 | 刷新队列杀进程丢失可接受；持久化收益低于复杂度（注释说明即可） |

## §5 codex 派发注意（沿用 §6 约束 + 本批特有）

1. **G16 踩坑预警**：TraktClient.post 现签名 `[String:String]` body；
   推送 history 需嵌套 JSON——用 JSONSerialization 组 `[String:Any]`
   再编码，避免 Codable 嵌套 let 坑（catch let 教训同类）。
2. **G14 踩坑预警**：DanmakuStore.parse 是 static，在线服务直接复用；
   不要新写第二套解析。
3. **G15 踩坑预警**：TVControlPayload 加字段是**可选字段**（旧 tvOS 收到
   新字段不崩；新 tvOS 收旧 payload 时 nil 降级）——Codable 可选天然满足，
   但要在 tvOS 渲染处守卫空数组。
4. **G18 踩坑预警**：LibraryRefreshQueue 用 NSObject + ObservableObject
   （同 DownloadManager 已验证模式）；Shared 内不得出现 iOS-only API。
5. 每子批交付：文件清单 + CI 风险点 + tvOS 兼容性自查（grep Shared 无
   未守卫 iOS-only API）+ commit 不 push（lead 确认后推）。