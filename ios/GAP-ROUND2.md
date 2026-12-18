# GAP-ROUND2：第二轮差距扫描（iOS/tvOS 实现 vs APK pro 逆向版）

> 日期：2026-12-17。基准：strings.xml 全量 1683 行功能地图 + `ios/Sources/`
> 50 文件约 14 100 行（HEAD=2b3f582，batch4a 已落地）。
> 上游台账：`GAP-ANALYSIS.md` §5（R1–R11）、`PLAN-PRO-GAP.md`（G1–G18）、
> `PLAN-BATCH4.md`（4a 已实现：G16 Trakt 推送/评分、G18 库级刷新、G14 在线弹幕 API）。
> 本文只记新事实：覆盖矩阵现状、R1–R11 消化核对、**两轮台账之外的新差距**、
> 打磨项、下一批建议。

## §1 覆盖矩阵（以 strings.xml 功能分组为轴）

状态图例：✅ 已实现 ｜ 🟡 部分实现（列缺口）｜ ❌ 缺失。

| 组 | strings.xml 代表键 | 状态 | iOS 现状（锚点）与缺口 |
|---|---|---|---|
| 会员/购买 | `vip_features`、`forever_pro`、`secret_title`、`play_billing_*` | ✅ | `iOS/MembershipView.swift`（权益两节 + 卡密兑换 + 恢复购买）；本地解锁 = Pro 基准（`Entitlements.swift`）；StoreKit 接入点保留在 `PurchaseService.swift`。billing 全套文案为 Android 计费语义，不复刻 |
| 官方账号 | `otp_code`、`change_email_title`、`delete_device` | ✅ | `iOS/AccountView.swift`：登录/注册/二步验证码/改邮箱/改密码/设备管理（服务器无端点时隐藏节）。G1 已兑现 |
| 导航/启动 | `app_home_config`、`launchTab` 语义（`vip_feature_sync_start`） | ✅ | `iOS/RootTabView.swift` 读 `hiddenTabs`/`launchTab`；`SettingsView.swift` APP 导航配置节（G9 已兑现） |
| 首页/轮播 | `home_banner`、`banner_show_overview`、`use_tmdb_home`、`home_view_pj_set_title` | 🟡 | 三态首页 + 轮播细配 + 继续观看 + 最近添加 + Trakt 日历分节（`iOS/HomeView.swift` 608 行）。**缺**：iOS 侧首页栏目显隐/排序（`home_view_pj_set_title`/`tmdb_order_tip`/`home_sort_way`——TV 有 `TVSectionStore` 而 iOS 首页无对应配置）、分类流行（`popular_gather_*`） |
| 资源库 | `main_library`、`media_filter_*` | 🟡 | 分面/网格列表/排序/年份类型筛选/评分角标/已看角标（`Shared/UI/LibraryView.swift` 626 行）。**缺**：`media_filter_*` 全维度——4K/蓝光/高清/SD/3D、播出状态（连载中/已完结）、缺集/未播、特别篇/特别收录、收藏筛选（现仅年份+类型） |
| 详情/元数据 | `meta_info_*`、`detail_show_external_ratings`、`stills_show`、`trailer_show`、`special_features`、`show_include`、`tag` | 🟡 | 演职员/国家/工作室/分级/标识/Emby 社区评分/章节/相似/选集/一键获取详情/写操作/Trakt 推送评分（`Shared/UI/DetailView.swift` 1117 行）。**缺**：外部平台评分四源（Trakt/IMDb/烂番茄/爆米花）、剧照、预告片、宣传语、标签、附加篇、包含在 |
| 播放器 | `long_press_title`、`auto_shutdown`、`next_ep`、`slide_preview`、`battery_tip`、`version_remember_*` | 🟡 | 倍速/长按/双击/缩放/定时关闭/连播/续播/从头询问/PiP/截图/直链模式（`Shared/UI/PlayerView.swift` 1093 行）。**缺**：片头片尾**时长配置**（`video_start_time`/`video_end_time`/`auto_jump`——现 `skipIntro()` 硬编码前 30 秒）、进度预览、亮度记忆/电量提示（AVPlayer 下可做亮度）、播放界面记忆模式、版本记忆 |
| 字幕 | `sub_scale`、`sub_delay`、`subtitle_remember`、`default_ass_override`、`first_sub_lan`、`add_subtitle_font` | 🟡 | 大小/延迟/位置/记忆/ASS 覆盖模式/在线字幕三源（assrt/OpenSubtitles/射手，`Shared/Services/SubtitleProvider.swift`）。**缺**：默认字幕语言/首选字幕语言（选轨优先级，`default_subtitle_language`/`first_sub_lan`）、本地字幕字体添加（`add_subtitle_font`；TV 字体下发已有 `TVFontStore`，播放器字体选择缺） |
| 弹幕 | `danmu_speed`、`top_danmu_lines`、`danmaku_bubble`、`danmaku_delay`、`danmu_typeface` | 🟡 | 开关/速度/大小/透明度/屏蔽词/顶部弹幕/本地导入/**在线 API**（4a：`DanmakuAPIService.swift` + `DanmakuAPIEditorView.swift`，`DanmakuOverlay.swift` 193 行）。**缺**：底部弹幕（仅屏蔽开关语义有 `disabled_bottom_danmu`）、行数控制（顶/底/滚动）、气泡/对冲/拖尾/头像、延迟、弹幕字体、同级弹幕自动下载 |
| 搜索 | `search_result_split`、`search_result_service_count`、`search_bit_with_size` | 🟡 | 聚合搜索/按服务分组/计数头/历史/防抖（`iOS/SearchView.swift`，G2 已兑现）。**缺**：码率/大小/分辨率展示开关（`search_bit_with_size`/`search_pixel`）、同时搜索本地库（`search_with_local_library`） |
| 下载 | `download_list`、`batch_download_select`、`download_path` | 🟡 | 队列/进度/暂停续传/重试/删除/导出（`Shared/Services/DownloadManager.swift` + `iOS/DownloadView.swift`）。**缺**：批量下载（`batch_download_select`）、下载路径选择、同目录文件、保存到相册 |
| 多服务/线路 | `multiple_line_manager`、`line_cloud_upload`、`first_service_priority`、`show_ping` | 🟡 | 多服务器 + 多线路 + 回退链 + 局域网优先 + 线路导出导入 + Jellyfin 探测（`ServerManager.swift` 332 行）。**缺**：线路云端上传/下载（`line_cloud_*` 三文案 + `line_sync_pro_required`）、首选进入服务排序（`first_service_priority`）、库列表延迟展示（`show_ping`/`ping_format`）、`media_server_certificate_warning_*` 证书警告弹窗流程（忽略域名已有，逐次确认弹窗缺） |
| 云盘/内容源 | `drive_115`、`pan_123`、`drive_189`、`guangya_drive`、`aliyun`、`smb_text`、`ed2k`、`nullbr_*` | 🟡 | Alist/WebDAV/Strm（`ContentSourceProvider.swift` 515 行）。**缺**：115/123/天翼/光鸭（G12，4b/4c）、百度/阿里/Google Drive/OneDrive/SMB/ed2k/Nullbr（台账未列，优先级低——Alist 已覆盖大半生态） |
| 本地库 | `nfo_scraping`、`batch_episode_*`（40+ 条）、`ai_scraping_model` | 🟡 | 目录书签 + 视频扫描 + NFO 解析展示（`LocalLibraryService.swift` 328 行 + `iOS/LocalLibraryView.swift`）。**缺**：批量编辑剧集信息/同步重命名源文件（`batch_episode_*` 整组，strings.xml 最大单组）、AI 刮削（`deepseek_scraping`）、同路径字幕/弹幕自动下载 |
| 媒体服务历史 | `media_server_history_*`（12 条） | 🟡 | 继续观看合并去重 ≤30（`HomeView.swift` + `WatchHistoryStore.swift`）。**缺**：平铺/按服务分类展示切换、参与历史的服务开关、时间线分组——整组设置未做 |
| Trakt | `trakt_calendar`、`trakt_history`、`vip_feature_sync_trakt` | ✅ | 设备码激活/追剧日历/历史拉取/推送/评分（4a：`TraktClient.swift` 335 行；`PlayerView.maybePushTraktHistory` 进度>80% 触发；`DetailView.swift:519-539` 手动推送+评分；开关+互斥 tip）。G16 已兑现 |
| TMDB | `tmdb_custom_*`（30+ 条）、`tmdb_send_to_tv_*` | 🟡 | key 配置/轮播源/搜索增强/一键获取详情（`TmdbClient.swift`）。**缺**：自定义栏目整组（G15，4b）——新增/编辑/删除/导入导出/发送 TV/重置 |
| TV 增强 | `scan_add_font`、`tmdb_send_to_tv`、`line_sync_pro_required` | ✅ | 发送到 TV + 栏目显隐排序下发 + 字体下发（`SendToTVService.swift` 341 行 + `tvOS/SendToTVReceiver.swift` + `TVHomeView.swift`）；tvOS 免登录直达。G4/G10 已兑现 |
| 外观 | `glass_ui_*`、`splash_screen`、`apply_icon`、`icon_theme`、`optional_theme_colors` | 🟡 | 主题色/玻璃 UI/开屏动画（`SplashScreen.swift`）/主题视频背景（`ThemeVideoBackground.swift`）/共享元素转场/应用图标名（`Theme.swift` 139 行）。**缺**：图标主题（`icon_theme` 自适应/黑/白——alternate icons 接入点）、玻璃采样率/文字色系细配、图标订阅（`subscription_icons`，可缓） |
| 设置余项 | `app_language_*`、`lock_password`、`floating_nav_bar`、`show_ping` | 🟡 | 九节 Form（`SettingsView.swift` 885 行）+ 缓存清理 + 证书忽略域名。**缺**：APP 语言（`app_language_*`，中文单语可接受）、密码锁（`lock_password` 三文案）、悬浮导航栏/顶栏模糊（`floating_nav_bar`/`top_bar_blur`）、`network_status` 无网提示 |
| 小组件 | `recent_history_widget_*`（6 条）、`widget_server_select` | ❌ | 无 WidgetKit target。最近观看小组件 + 服务选择整组缺 |
| 计划任务 | `scheduled_tasks`、`task_*`（14 条） | ❌ | 无任务编排（自建服务定时刷新语义；官方服务器任务接口 RE 细节不足） |
| 流媒体平台 | `streaming_platform_*`（3 条） | ❌ | 无流媒体平台分节（拖拽排序/显隐） |
| 投屏 | `Cast` | ❌ | 播放器无 AVRoutePickerView/Chromecast 语义 |
| 音乐服务 | `music_service` | ❌ | 无（低优先级） |

### R1–R11 消化核对（GAP-ANALYSIS §5）

| R | 内容 | 状态 |
|---|---|---|
| R1 | 线路/云存储/Strm/本地库 | 🟡 线路✅、Alist/WebDAV/Strm✅、本地库+NFO✅；四网盘（→G12/4b）、线路云同步（新差距 N7）未做 |
| R2 | Jellyfin/Plex/飞牛 | 🟡 Jellyfin✅；Plex 仍仅枚举位（`EmbyModels.swift:161`，→4c）；飞牛未接（G13 结论：Emby 兼容即覆盖，~100 行未做） |
| R3 | 在线字幕 + 弹幕在线 API | ✅ 三源字幕 + 弹幕在线 API（4a）均落地 |
| R4 | TMDB | ✅ key/轮播/搜索/一键详情；自定义栏目归 G15（4b） |
| R5 | Trakt | ✅ 4a 后闭环（登录/日历/历史/推送/评分） |
| R6 | 官方账号 UI | ✅ AccountView 全量 |
| R7 | 云同步 | 🟡 APP 配置云同步✅（`CloudSyncService.swift`）；资源库云端同步、历史记录服务同步（`history_sync_by_af_server`）缺 |
| R8 | 外观/交互 | ✅ 基本闭环（开屏/图标/主题视频/转场/玻璃）；图标主题归打磨 |
| R9 | TV 增强 | ✅ 发送/栏目/字体全落地 |
| R10 | 播放器余项 | ✅ 第三方播放器（`preferredPlayer`）+ 地址模式（`streamAddressMode`） |
| R11 | 设置余项 | ✅ 导航配置/启动设置/日志导出（WriteLogView ShareLink）/证书忽略域名接入 |

**结论：R1–R11 无整项遗漏**；未消化部分均已挂入 G12/G13/G15（4b/4c）或本轮新差距。

## §2 新差距（G1–G18、R1–R11 之外）

### N1（P1）片头片尾时长配置与自动跳转
- 现状：`PlayerView.skipIntro()` 固定「前 30 秒」（PlayerView.swift:751-753），设置只有总开关 `skipIntroEnabled`。
- 目标：`start_end_time_title`「片头片尾时长」+ `video_start_time`/`video_end_time` 秒数配置 + `auto_jump`「开启后会自动跳转设置时长位置」。
- 要点：AppSettings 新键 `afusekt.settings.introSeconds`/`outroSeconds`（默认 30/10）；SettingsView 播放器节两行 Stepper；PlayerView 读值 + 自动跳转（片尾提示条出现时若 autoJump 开则自动播下一集，现提示条已存在）。~150 行。

### N2（P1）详情页外部平台评分
- 现状：详情仅 Emby `CommunityRating`（DetailView.swift:221-231）；`detail_show_external_ratings`/`banner_show_external_ratings`「展示 Trakt、IMDb、烂番茄和爆米花观众评分」整组未做。
- 目标：详情页简介下方一行外部评分。
- 要点：EmbyItem.ProviderIds 已有 imdb/tmdb → Trakt `/movies/{id}?...` 或 IMDb 评分需额外源；**零依赖约束下建议只做 TMDB 详情已有的 rating + Trakt ratings**（TraktClient 已登录），取不到隐藏整行；设置开关 `afusekt.settings.showExternalRatings`。~200 行。

### N3（P1）默认字幕语言 / 首选字幕语言
- 现状：字幕轨手动切换，无默认选轨。
- 目标：`default_subtitle_language`「选择语言后会在详情页和播放页优先选择匹配字幕」。
- 要点：AppSettings 键 `afusekt.settings.defaultSubtitleLanguage`（空=自动）；PlayerView 轨道加载完成后优先选匹配语言轨（现有 mediaSelection 回退骨架处）；SubtitleSearchView 结果排序加权。~120 行。

### N4（P2）媒体服务历史设置（`media_server_history_*` 整组）
- 现状：继续观看固定合并去重 ≤30。
- 目标：平铺/按服务分类切换、参与服务开关、时间线分组（`media_server_history_flat`/`by_service`/`timeline_enable`）。
- 要点：AppSettings 三键；HomeView 继续观看节按配置分叉渲染（WatchHistoryStore 已含 serverID，数据够）。~250 行。

### N5（P2）最近观看小组件（`recent_history_widget_*`）
- 现状：无 WidgetKit。
- 目标：桌面小组件展示最近观看（`recent_history_widget_empty_tip` 空态文案、`widget_server_select` 服务选择）。
- 要点：新 WidgetKit extension target（**需改 project.yml**，是本轮唯一动工程配置的项）；读 App Group JSON（WatchHistoryStore 格式）；tvOS 无小组件语义，target 仅 iOS。~250 行。

### N6（P2）资源库全维度筛选（`media_filter_*` 扩充）
- 现状：年份/类型筛选。
- 目标：补 4K/蓝光/高清/SD/3D、播出状态、未播/缺集、特别篇、收藏（`media_filter_active_count`「筛选，已启用 %1$d 项」计数头）。
- 要点：LibraryView 筛选 sheet 扩展 + 本地谓词（EmbyItem 已有 mediaStreams/bitrate 字段，G2 时加过）；筛选状态持久化键 `afusekt.settings.libraryFilters`。~300 行。

### N7（P2）线路云端同步 + 首选服务排序
- 现状：线路本地管理✅；`line_cloud_upload`/`line_cloud_download`/`first_service_priority`/`show_ping` 缺。
- 要点：CloudSyncService 快照已含线路（G6 规格）——补「仅线路」单向上传/下载 + 确认文案（`line_cloud_download_confirm`）；ServerManager 加 `preferredOrder` + 长按排序视图。~250 行。

### N8（P2）投屏（`Cast`）
- 现状：无。
- 要点：PlayerView `#if os(iOS)` 加 AVRoutePickerView（UIKit 内建，零依赖）；tvOS 天然 AirPlay。~40 行。

### N9（P2）密码锁 / APP 语言
- 现状：均无。
- 要点：密码锁 = FaceID/Passcode 门槛（LocalAuthentication 内建，`lock_password` 三文案）；APP 语言在中文单语下**建议缓做**（文案层无 Localizable 体系，做一半收益低）。密码锁 ~80 行。

### N10（P2）计划任务 / 流媒体平台分节
- 现状：均无；`scheduled_tasks`（任务编排）与 `streaming_platform_settings`（平台显隐排序）依赖官方服务器接口 RE 细节不足或纯本地配置。
- 建议：流媒体平台分节可做（本地排序/显隐壳，~150 行）；计划任务缓做（等 RE 补细节）。

## §3 打磨项（低成本）

| # | 项 | 说明 |
|---|---|---|
| P-a | 错误态统一 + 重试 | `load_failed`/`try_again`/`service_error` 文案已备：HomeView/LibraryView/ContentSourceBrowserView 加载失败当前多为静默或裸文本，统一为「错误 + 重试按钮」模式 |
| P-b | 空状态文案贴原文 | `no_content`「暂无内容」、`results_empty`「什么都没找到」、`trakt_calendar_empty`「该日期暂无更新」——空节当前多直接隐藏，至少 Trakt 日历/搜索空结果给文案 |
| P-c | 骨架屏 | 首页分节加载占位（灰色圆角矩形 + shimmer 可省，静态占位即可），替代裸 ProgressView |
| P-d | 无障碍 | PosterCell `accessibilityLabel`（片名+年份+已看状态）；PlayerView 手势区 `accessibilityHint`；tvOS 焦点缩放已有——补 DetailView tvOS 分支的 `focusableSection` 一致性检查 |
| P-e | TV 焦点守卫复查 | 4a 新增的 LibraryRefreshQueue toast/评分弹层在 tvOS 上的焦点行为自查（PLAN-BATCH4 §5.3 的可选字段守卫模式推广到 4b） |
| P-f | Haptics | 标记已看/发送到 TV 成功加 `.success` 反馈通知（内建 API，iOS 侧 ~10 行/处） |
| P-g | 证书警告弹窗 | `media_server_certificate_warning_message` 长文案已备：URLSession 证书失败时先弹窗确认再入忽略列表（现多为静默降级） |
| P-h | 图标主题 | `icon_theme` 三态 → `CFBundleAlternateIcons` 接入点（Info 侧预留 + 设置行，实际图标资产后续补） |

## §4 建议下一批（CI 绿后）

**推荐：batch 4b 按计划执行，并在其前挂一个「4b-0 打磨小批」。**

| 子批 | 内容 | 行数估计 | 理由 |
|---|---|---|---|
| **4b-0** | N1 片头片尾时长 + N2 外部评分 + N3 默认字幕语言 + P-a/P-b/P-c 打磨 | ~500–650 | 三项均为「已声明文案但半空」的高频日常项（跳过按钮硬编码 30 秒是 Pro 权益文案的不一致点）；全走 AppSettings+现有视图小改，零新架构，与 4b 主体无文件冲突面（N1 动 PlayerView/Settings，N2 动 DetailView，均不与 G12/G15 主战场重叠） |
| **4b** | G12 云盘 115+123 → G15 自定义栏目（PLAN-BATCH4 §3 原案） | ~1 200–1 600 | 维持原排序：G12 外部 API 不确定性最大先做；G15 动 HomeView/TVHomeView 渲染面，需 4a 消化稳定后进 |
| **4c** | G12 天翼+光鸭 → G13 Plex 映射层 → G14 Bangumi（原案不变）；从 N4/N6/N7 中按需补 | ~1 000–1 300+ | Plex 回归面最大单独一批；N 系列 P2 项作 4c 机动填充 |
| 缓做 | N5 小组件（唯一动 project.yml 的项，单独批次便于 CI 隔离）、N8 投屏、N9 密码锁、计划任务、流媒体平台 | — | 小组件改工程配置，混入大批次会放大 CI 排查面 |

约束（沿用 PLAN-PRO-GAP §6）：零第三方依赖；Swift 5.9 保守风格（仅 CI 编译验证）；
tvOS 17+ API `#available` + 属性级 `@available` 双保险；新文件只放
`Sources/Shared/**`（iOS-only 用 `#if os(iOS)`）、`Sources/iOS/`、`Sources/tvOS/`；
持久化 App Group UserDefaults + SecretStore(Keychain)；文案贴 strings.xml 原文。

4b-0 踩坑预警：
1. N2 外部评分只做「TMDB rating + Trakt ratings」两源——IMDb/烂番茄/爆米花无免费无键端点，别为凑四源引爬虫。
2. N1 自动跳转复用现有片尾提示条逻辑，别新写计时器。
3. N3 选轨在轨道异步加载完成后触发一次即可（标志位防重复），别监听每次轨道变化。