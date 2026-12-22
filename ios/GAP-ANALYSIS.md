# AfusektSwift 与原版（Android 3.4.5 / App Store）差距分析

> 目的：iOS 定制版向原版**功能全量对齐**（iOS 手机端优先）。
> 依据：`jadx-out/sources/defpackage/`（反编译 Java）、`apktool-out/res/values/strings.xml`
>（1600+ 条 UI 文案 = 功能地图）、`REVERSE-ENGINEERING.md` §2–§6。

## 0. 现状盘点（2026-12-16）

| 层 | 现有 | 规模 |
|---|---|---|
| 数据 | `EmbyClient`（认证/首页/Items/子项/搜索/图片流/播放地址/RemoteSearch-Apply/MetadataEditor/Images/Progress/Playlists，~20 端点）、`EmbyModels`（ServerConfig/Item/User/Playlist/WriteRecord） | 够用，需扩展 |
| 服务 | `WriteBridge`（App Group 局域网写入桥）、`LibrarySync`、`PurchaseService`（本地 PRO）、`Telemetry`（Null）、`OfficialAccountService`（Remote/NoLogin） | 定制点齐全 |
| UI | RootView、ServerSetupView、LibraryView（列表雏形）、DetailView（四项写操作）、PlayerView（AVKit 骨架 + 音轨/字幕菜单 + 进度上报）、SettingsView（PRO 状态 + 开关）、WriteLogView、TVHomeView（tvOS 首页） | **骨架级** |

结论：数据/服务层可复用，**缺口集中在 UI 功能层**——原版是 11.7k 类、
1600+ 条文案的完整产品，当前 iOS 是 21 文件骨架。

## 1. 原版功能地图（按用户可见面分组）

### A. 导航与首页
- 底部/侧边导航：媒体库首页、资源库、发现/搜索、下载、设置（APP 导航可配置）。
- 首页形态可切换：**推荐轮播**（TMDB 热门/本地库轮播，可配清晰度、简介显隐、
  栏目隐藏）/ 媒体库首页（按资源库分类）/ 本地库首页（播放记录展示）。
- 首页栏目：轮播图、继续观看（合并所有服务、按最近观看排序、最多 30 条、
  相同外部 ID 去重）、媒体服务行数/顶部图片/轮播图片配置。
- Trakt 追剧日历（与聚合历史互斥）；「接下来」可关。

### B. 资源库（媒体库）
- 多资源库管理：选择库、平铺分类、网格/列表布局切换、名称/年份排序、
  基础筛选（年份/类型/地区）、封面标识（评分/已看/未播）、艺术图/Logo 优先。
- 电影/电视剧/季度/单集层级浏览；合集；自定义栏目（导入/导出/发送到 TV）。
- 库管理：刷新元数据、扫描媒体库、NFO 刮削（选中库）、AI 刮削、
  差异删除、后台刷新队列、重命名同步。

### C. 详情与元数据
- 详情：剧情、演职员（作为导演/演员/编剧）、出品国家、工作室、发行日期、
  家长分级、Imdb/TMDB/TVDB 标识、公众评分（Trakt/IMDb/烂番茄/爆米花）、
  章节（可开关）、相似推荐、其他服务相关资源（按码率排序）。
- 剧集：季度切换、集数列表、播出日期、剧集图片、一键获取详情（TMDB 匹配）、
  保存剧集信息。
- 写操作（已实现）：RemoteSearch/Apply、MetadataEditor、Images 上传、
  Playlists；删除（Plex 权限）、收藏。

### D. 播放器
- 内核：Exo（默认）/ MPV（高级：GPU Next、缓存、mpv.conf、远程控制）/
  第三方播放器；ISO 主标题、蓝光 PGS、ASS 扩展、杜比视界。
- 控制：倍速（长按快进/左右滑动/自动消失提示）、双指缩放、左右双击快进退、
  小窗/后台播放、回到桌面续播、定时关闭、片头片尾跳过（PRO）、
  从头播放询问、截图保存相册、快捷播放器切换。
- 字幕：大小/延迟/位置/字体（本地字体上传 TV）、ASS 覆盖模式（force/strip）、
  字幕记忆（影片/季优先）、在线字幕（OpenSubtitles 20 次/天、assrt.net、
  射手网）、同级字幕/弹幕。
- 弹幕：开关/速度/大小/透明度/间距/描边/屏蔽词/顶底弹幕/数量限制/导入导出。
- 音频：音轨切换、强制立体声、多声道修复、倍率统一。
- 进度：播放记录（本地+服务同步）、上次播放接近结尾询问、观看历史同步
  （Trakt/历史记录服务）、剩余时间/进度显示。

### E. 搜索
- 全局搜索（词/别名）、多服务搜索（拆分展示、N 个服务有结果）、
  本地库同时搜索、搜索历史、在线搜索。

### F. 多服务与云盘（AfuseKt 特色）
- 媒体服务：Emby/Jellyfin/Plex/原生飞牛，多服务器、启动首页指定、
  服务历史聚合、删除设备。
- 云盘/网络：115/123/天翼/光鸭网盘、Alist、WebDAV、SMB、ed2k、Nullbr、
  Strm 直播放、多线路管理（请求/同步/备用线路/优先局域网线路）、
  线路导出导入（快捷配置其他 APP）。

### G. 下载
- 下载列表/路径/任务（开始/停止/后台）、导出到下载文件夹、
  同目录文件、保存到相册。

### H. 外观与个性化
- 主题：主题色/基色/主题视频/主题曲、玻璃 UI（容器玻璃样式、图标主题、
  悬浮导航栏）、开屏动画、应用图标、共享元素动画、二次确认。
- 首页轮播详细设置、封面配置、展示方式（以播放记录展示等）。

### I. 账户/会员/同步
- 官方账号（attemptd.work）：登录/注册/二步验证码/修改邮箱密码/设备管理。
- 会员：Google Play 订阅（月/年）+ 永久会员 + Pro 升级（含 TV 使用权、
  云端上传拉取同步）、卡密兑换、恢复购买、会员权益页。
- 云同步：APP 配置云同步（上传/拉取/删除，设备间复用）、
  资源库云端同步（Pro）、观看历史同步。

### J. 设置（bc8 分组，A/B/D/G/L 编码键）
- 全局/通用、APP 配置同步、导航配置、启动设置、播放器（三端各自设置）、
  字幕、弹幕、下载、媒体库、服务配置、外观主题、关于（app 信息/日志/缓存清理）。

### K. TV 端
- 设备码扫码登录（已绕过）、TV 首页海报墙、二维码发送到 TV/上传字体、
  资源库同步接收、TV PRO 会话（手机授权）。

## 2. 差距结论（当前 iOS vs 原版）

| 域 | 现状 | 差距 |
|---|---|---|
| 导航/首页 | RootView 二选一（Setup/Library） | 缺：TabView 导航壳、轮播首页、继续观看、多栏目 |
| 资源库 | LibraryView 平铺列表 | 缺：多库、层级（季/集）、网格/列表、排序筛选、合集 |
| 详情 | DetailView 基本信息+写操作 | 缺：演职员、评分、章节、相似推荐、季度/集数 UI |
| 播放器 | AVKit + 菜单骨架 | 缺：倍速/手势/字幕引擎/弹幕/定时关闭/续播/下一集 |
| 搜索 | fetchSearchResults 有端点无 UI 深度 | 缺：多服务拆分、历史、筛选 |
| 多服务 | 单服务器 App Group 配置 | 缺：多服务器管理、切换、云盘/线路（可后置） |
| 下载 | 无 | 全缺（可后置） |
| 外观 | 默认 SwiftUI 样式 | 缺：主题色/玻璃 UI/深色优先 |
| 账户/会员 | NoLogin + 本地 PRO | 缺：会员权益页、卡密（可后置） |
| 设置 | 5 开关页 | 缺：bc8 分组对齐（播放器/字幕/外观/库） |

## 3. 实施分期（iOS 手机端优先）

### Phase A —— 浏览主干（本次派发）
1. **导航壳**：iOS TabView（首页/资源库/搜索/下载占位/设置），tvOS 不受影响。
2. **多服务器**：ServerManager（App Group 存多份 EmbyServerConfig + 当前选择），
   ServerSetupView 扩展为「服务列表 + 添加/编辑/删除/切换」，沿用 mDNS 发现。
3. **首页**：轮播（Top 推荐，复用 Emby `/Items` LatestItems + TMDB 可选）+
   「继续观看」（播放记录，合并排序去重 ≤30）+「最近添加」横向 rows。
4. **资源库**：电影/电视剧分面、网格/列表切换、排序（名称/年份）、
   年份/类型筛选、海报墙（LazyVGrid + 图片缓存）、季度/集数层级下钻。
5. **搜索页**：关键词 + 多服务结果分组 + 历史（App Group/MMKV 风格本地存储）。
6. **外观基座**：深色优先 + 主题色（可选色板）+ 毛玻璃容器组件，全端共用。
7. 文案尽量取自 `apktool-out/res/values/strings.xml`（中文）。

### Phase B —— 播放与个性化
1. **播放器增强**：倍速菜单+长按快进、双击快进退、音轨/字幕真切换
  （AVPlayer group 切换）、字幕大小/延迟、定时关闭、下一集/上一集、
   从头播放询问、续播记忆、截图、小窗/后台音频。
2. **详情页增强**：演职员、评分、章节、相似推荐、选集 UI、写操作入口保留。
3. **设置对齐**：bc8 分组（播放器/字幕/外观/资源库/网络/关于）+ 缓存清理。
4. **弹幕覆盖层**（TimelineView + Canvas，可选开关）。
5. **下载队列**（URLSession background + 下载列表页）。
6. 会员权益页 + 卡密兑换 UI（本地解锁语义不变）。

### Phase C（可选/后置）
- 云盘/多线路管理（115/123/Alist/WebDAV/SMB）、Trakt、NFO/AI 刮削、
  配置云同步、TV 端对齐扩展、真机签名分发。

## 4. 技术约束（每期都要遵守）

- **CI 唯一验证环境**：本机无 Xcode，所有编译错误经 GitHub Actions
  （macos-15 + Xcode 26.3）暴露 → 新代码尽量保守，避免实验性 API。
- **Shared 目录双平台编译**：`Sources/Shared/**` 同时进 iOS 和 tvOS target。
  iOS-only 修饰符（`navigationBarTitleDisplayMode`、`TabView` 样式差异等）
  必须 `#if os(iOS)` 守卫；tvOS 17+ API（`Menu` 等）用 `#available` +
  属性本体 `@available` 或降级实现；UIKit 访问包 `#if canImport(UIKit)`。
- iOS-only 视图放 `Sources/iOS/`，tvOS-only 放 `Sources/tvOS/`。
- Swift 5.9、iOS/tvOS 16.0+、无第三方依赖、XcodeGen 管理
 （新文件只需落在 sources 路径内，改 `project.yml` 仅在新增目录时）。
- 并发：Swift Concurrency（async/await），`SWIFT_STRICT_CONCURRENCY=minimal`；
  跨 actor 状态走 `AppState`（MainActor）。
- 持久化：App Group `group.com.attempt.afusekt`（UserDefaults suite）+
  文件缓存（图片/记录），与 WriteBridge/LibrarySync 现有约定一致。
- 图片：`URLCache`/自管 `NSCache` + 异步加载（无 Kingfisher 等依赖）。
- 提交后推 `cloud/dev` 触发 CI；产物 .ipa 不变。
## 5. Phase A/B 完成后的剩余差距（2026-12-16 22:30 更新）

### 已完成
- **Phase A**：导航壳（iOS TabView 五 tab）、多服务器管理（Keychain token、
  去重、迁移/收编）、首页（轮播 + 继续观看 + 最近添加）、资源库（分面/网格列表/
  排序筛选/层级下钻）、搜索（防抖/分组/历史）、外观基座（主题色/玻璃容器）。
- **Phase B**：播放器（倍速/手势/音轨字幕真切换/定时关闭/选集连播/续播/
  从头询问/PiP/截图/字幕记忆）、详情页（演职员/评分/标识/章节/相似/收藏/删除/
  选集 UI）、设置九节对齐、弹幕覆盖层（本地导入 + 设置联动）、下载队列、
  会员权益页 + 卡密兑换。

### 剩余差距（按原版功能地图）
| # | 域 | 缺口 | 量级 |
|---|---|---|---|
| R1 | 服务/线路 | **多线路管理**（线路模型：名称/URL/备用/局域网优先；向服务请求线路；手动增删；线路导出/导入 JSON「快捷配置其他 APP」）；**云存储接入**（Alist 开放 API、WebDAV 通用、115/123/天翼/光鸭开放 API、SMB/ed2k/Nullbr 评估）；Strm 地址直接播放；本地库（文件扫描/NFO 刮削/重命名同步/后台刷新） | 大（原版特色主体） |
| R2 | 服务类型 | Jellyfin 识别（Emby 兼容 + 版本探测）、Plex（独立 REST：媒体库/播放/删除）、原生飞牛 API | 中 |
| R3 | 在线字幕 | assrt.net（免 key，20 次/天语义）、OpenSubtitles（key）、射手网（key）：搜索/下载/按集关联/字幕文件存储；弹幕在线 API 源（导入已有） | 中 |
| R4 | TMDB | API key 配置；首页轮播数据源（Trending/本周热门，次日生效语义）；搜索增强（剧名/年份/ID 匹配）；详情「一键获取详情」（TMDB 匹配写回 Emby） | 中 |
| R5 | Trakt | PIN/OAuth 登录、追剧日历、观看历史/进度同步、评分同步（与聚合历史互斥语义） | 中 |
| R6 | 官方账号 UI | 登录/注册/二步验证码/修改邮箱密码/设备管理（RemoteOfficialAccountService 协议已存在，缺 UI）；会员状态验证/恢复购买（Google Play → StoreKit 接入点） | 中 |
| R7 | 云同步 | APP 配置云同步（上传/拉取/删除，设备复用，「⚠️ 更改邮箱全部失效」语义）；资源库云端同步（Pro 权益） | 中 |
| R8 | 外观/交互 | 开屏动画、应用图标（alternate icons）、主题视频/主题曲、共享元素动画（matchedGeometryEffect）、二次确认开关、图标主题 | 小-中 |
| R9 | TV 增强 | 二维码发送到 TV（局域网/App Group）、扫码上传字体、TV 首页栏目配置 | 小-中 |
| R10 | 播放器余项 | 第三方播放器（VLC/Infuse 打开）、播放地址模式（原始/转码）、弹幕屏蔽词已有 | 小 |
| R11 | 设置余项 | APP 导航配置、启动设置（指定媒体服务首页）、异常日志/导出日志、全局 HTTPS 证书忽略域名（设置已有，EmbyClient 接入） | 小 |

### 平台性差异说明（不追求复刻）
- MPV/EXO 双内核、Anime4K、HDR FEL 合成、mpv.conf、蓝光 ISO/PGS：
  AVPlayer 平台限制，iOS 以「第三方播放器打开」+ 设置项语义对齐，内核能力注释说明。
- Google Play 计费 → iOS 对应 StoreKit（当前 LocalUnlockPurchaseService 语义保留，
  PurchaseService 协议已留换回点）。

### Phase C / D 划分
- **Phase C（内容源与服务）**：R1 线路系统 + Alist/WebDAV + Strm + Jellyfin 识别
  （must）；R3 在线字幕（assrt 优先）；R4 TMDB；R5 Trakt；R2 Plex/飞牛（stretch）；
  R1 的 115/123/天翼/光鸭 与本地库 NFO（stretch）。
- **Phase D（账号/同步/打磨/TV）**：R6 账号 UI；R7 云同步；R8 外观打磨；
  R9 TV 增强；R10/R11 播放器与设置余项。
