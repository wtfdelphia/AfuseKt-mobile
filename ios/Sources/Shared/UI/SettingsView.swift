import SwiftUI

/// 设置页（Phase B §3 对齐 Android 版设置分组）：
/// 会员 / 播放器 / 字幕 / 弹幕 / 外观 / 资源库 / 网络 / 服务器 / 关于。
/// - 全部使用双端可用 API（Form + Section + Toggle + Picker + Slider + TextField），
///   iOS-only 的会员权益页入口用 `#if os(iOS)` 守卫；
/// - 新设置项统一落 `AppSettings`（App Group 持久化），主题色沿用 `ThemeStore`。
struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var appSettings = AppSettings.shared
    @ObservedObject private var theme = ThemeStore.shared

    @State private var isRestoring = false
    @State private var restoreMessage: String?
    @State private var showClearCacheConfirm = false
    @State private var clearCacheMessage: String?

    // Phase C —— Trakt 设备码激活 / TMDB
    @ObservedObject private var contentManager = ContentSourceManager.shared
    @State private var traktDeviceCode: TraktDeviceCode?
    @State private var traktMessage: String?
    @State private var manualTraktToken = ""

    private var entitlements: EntitlementStore { appState.entitlements }

    /// 默认倍速候选（与播放器 PlayerView.playbackRates 对齐）。
    private static let playbackRateOptions: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        NavigationView {
            Form {
                membershipSection
                playerSection
                subtitleSection
                onlineSubtitleSection
                danmakuSection
                appearanceSection
                librarySection
                contentSourceSection
                networkSection
                tmdbSection
                traktSection
                serverSection
                aboutSection
            }
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    // MARK: 会员

    /// 会员区（对应 Android 版 Google tier）：状态 + 商品列表 + 恢复购买；
    /// iOS 另加「查看会员权益」入口（MembershipView，卡密兑换在那一侧）。
    private var membershipSection: some View {
        Section {
            HStack {
                Image(systemName: entitlements.isPro ? "crown.fill" : "crown")
                    .foregroundStyle(.yellow)
                VStack(alignment: .leading) {
                    Text(entitlements.isPro ? "永久 PRO 已解锁" : "免费版本")
                        .font(.headline)
                    Text("tier = \(entitlements.tier) · roles = \(entitlements.officialRoles.joined(separator: ","))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if entitlements.isPro {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            #if os(iOS)
            // 官方账号入口（G1）：登录状态行 + AccountView
            // （isLoggedIn 非 Observable——返回设置页时下次进入刷新，可接受）。
            NavigationLink {
                AccountView()
            } label: {
                HStack {
                    Label("官方账号", systemImage: "person.crop.circle")
                    Spacer()
                    Text(appState.accountService.isLoggedIn ? "已登录" : "未登录")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            NavigationLink {
                MembershipView()
            } label: {
                Label("查看会员权益", systemImage: "crown")
            }
            #endif
            ForEach(appState.purchaseService.products) { product in
                HStack {
                    Text(product.title)
                    Spacer()
                    Text(product.priceDisplay)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Button {
                restore()
            } label: {
                HStack {
                    if isRestoring { ProgressView() }
                    Text("恢复购买（本地解锁）")
                }
            }
            .disabled(isRestoring)
            if let restoreMessage {
                Text(restoreMessage).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("会员（对应 Android 版 Google tier）")
        }
    }

    // MARK: 播放器

    private var playerSection: some View {
        Section("播放器") {
            Picker("默认倍速", selection: $appSettings.defaultPlaybackRate) {
                ForEach(Self.playbackRateOptions, id: \.self) { rate in
                    Text(String(format: "×%.2g", rate)).tag(rate)
                }
            }
            Toggle("片头片尾跳过", isOn: $appSettings.skipIntroEnabled)
            Toggle("自动下一集", isOn: $appSettings.autoNextEpisode)
            Toggle("从头播放提示", isOn: $appSettings.promptPlayFromStart)
            #if os(iOS)
            Toggle("后台播放", isOn: $appSettings.backgroundPlayback)
            #endif
            Toggle("播放器截图", isOn: $appSettings.screenshotEnabled)
        } footer: {
            Text("「从头播放提示」：上次播放接近结尾时询问是否从头播放，关闭后直接续播。")
        }
    }

    // MARK: 字幕

    private var subtitleSection: some View {
        Section("字幕") {
            VStack(alignment: .leading) {
                Text("默认字幕大小：×\(String(format: "%.1f", appSettings.subtitleSize))")
                Slider(value: $appSettings.subtitleSize, in: 0.5...3.0, step: 0.1)
            }
            VStack(alignment: .leading) {
                Text(String(format: "默认字幕延迟：%.1f 秒", appSettings.subtitleDelay))
                Slider(value: $appSettings.subtitleDelay, in: -10...10, step: 0.5)
            }
            Toggle("字幕记忆", isOn: $appSettings.subtitleMemoryEnabled)
            Picker("默认 ASS 覆盖模式", selection: $appSettings.assOverrideMode) {
                ForEach(AssOverrideMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
        } footer: {
            Text("开启字幕记忆后，影片或季已保存的大小优先。ASS/SSA 通常使用字幕自带样式；force 可使用所选字体，strip 仅保留文本。")
        }
    }

    // MARK: 弹幕

    private var danmakuSection: some View {
        Section("弹幕") {
            Toggle("弹幕总开关", isOn: $appSettings.danmakuEnabled)
            if appSettings.danmakuEnabled {
                VStack(alignment: .leading) {
                    Text("弹幕速度：×\(String(format: "%.1f", appSettings.danmakuSpeed))")
                    Slider(value: $appSettings.danmakuSpeed, in: 0.3...3.0, step: 0.1)
                }
                VStack(alignment: .leading) {
                    Text("弹幕大小：×\(String(format: "%.1f", appSettings.danmakuSize))")
                    Slider(value: $appSettings.danmakuSize, in: 0.5...2.5, step: 0.1)
                }
                VStack(alignment: .leading) {
                    Text("弹幕透明度：\(Int(appSettings.danmakuOpacity * 100))%")
                    Slider(value: $appSettings.danmakuOpacity, in: 0.2...1.0, step: 0.05)
                }
                Toggle("顶部弹幕", isOn: $appSettings.danmakuShowTop)
                TextField("屏蔽词（逗号分隔）", text: $appSettings.danmakuBlockWords)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
            }
        } footer: {
            Text("弹幕来自本地导入（详情页「导入弹幕」，支持 .json / .xml）；tvOS 端默认关闭。")
        }
    }

    // MARK: 外观

    private var appearanceSection: some View {
        Section("外观") {
            ForEach(ThemeColorOption.allCases) { option in
                Button {
                    theme.colorOption = option
                } label: {
                    HStack {
                        Circle()
                            .fill(option.color)
                            .frame(width: 22, height: 22)
                        Text(option.displayName)
                            .foregroundStyle(.primary)
                        Spacer()
                        if theme.colorOption == option {
                            Image(systemName: "checkmark")
                                .foregroundStyle(theme.accent)
                        }
                    }
                }
            }
            Toggle("玻璃 UI", isOn: $appSettings.glassUIEnabled)
        } footer: {
            Text("深色优先配色跟随系统；玻璃 UI 关闭后毛玻璃容器降级为半透明纯色。")
        }
    }

    // MARK: 资源库

    private var librarySection: some View {
        Section("资源库") {
            Toggle("默认网格布局", isOn: $appSettings.libraryGridLayout)
            Toggle("封面评分标识", isOn: $appSettings.ratingBadgeEnabled)
            Toggle("优先展示艺术图", isOn: $appSettings.preferArtwork)
        } footer: {
            Text("「优先展示艺术图」开启后优先使用艺术图，没有则使用名称 Logo（当前以海报接口为准，接入点见 PosterCell）。")
        }
    }

    // MARK: 网络

    private var networkSection: some View {
        Section("网络") {
            Toggle("服务器发现优先走局域网 mDNS", isOn: $appSettings.preferLANDiscovery)
            HStack {
                Text("图片缓存上限")
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: Int64(ImageLoader.totalCostLimitBytes), countStyle: .memory))
                    .foregroundStyle(.secondary)
            }
            Button {
                ImageLoader.clearCache()
                clearCacheMessage = "图片缓存已清理"
            } label: {
                Text("清理图片缓存")
            }
            if let clearCacheMessage {
                Text(clearCacheMessage).font(.footnote).foregroundStyle(.secondary)
            }
            TextField("APP 全局忽略 HTTPS 证书域名", text: $appSettings.ignoredCertificateHosts)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                #endif
        } footer: {
            Text("忽略证书域名作用于 EmbyClient 的 API 请求，支持 *.domain 通配；多个域名用逗号分隔，留空恢复严格验证。视频流由 AVPlayer 直连、不走该 URLSession——自签名证书服务器可能列表正常但无法播放（三轮返工 #5）。")
        }
    }

    // MARK: 服务器

    private var serverSection: some View {
        Section("Emby 服务器") {
            if let config = appState.serverConfig {
                LabeledContent("名称", value: config.name)
                // Phase C：展示生效线路地址（局域网优先 → 主线路 → 备用 → 原始）。
                LabeledContent("地址",
                               value: "\(config.effectiveBaseURL.hostString):\(config.effectiveBaseURL.port ?? config.port)")
                LabeledContent("用户", value: config.userName.isEmpty ? config.username : config.userName)
            } else {
                Text("未配置").foregroundStyle(.secondary)
            }
        }
    }

    // MARK: 关于

    private var aboutSection: some View {
        Section("关于") {
            LabeledContent("版本", value: Self.appVersion)
            NavigationLink {
                WriteLogView()
            } label: {
                Label("写入记录", systemImage: "square.and.pencil")
            }
            Button {
                showClearCacheConfirm = true
            } label: {
                Text("清理缓存（图片 + 观看记录）")
            }
            Text("定制版：永久 PRO · 无遥测/更新 · TV 免登录 · 局域网写入桥。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .confirmationDialog("清理图片缓存与观看记录？", isPresented: $showClearCacheConfirm) {
            Button("清理", role: .destructive) {
                ImageLoader.clearCache()
                WatchHistoryStore.shared.clear()
                clearCacheMessage = "缓存与观看记录已清理"
            }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: 在线字幕（Phase C C3）

    private var onlineSubtitleSection: some View {
        Section("在线字幕") {
            Toggle("在线字幕", isOn: $appSettings.onlineSubtitleEnabled)
            TextField("assrt.net token（可留空免 key）", text: $appSettings.assrtToken)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            TextField("OpenSubtitles API key", text: $appSettings.openSubtitlesApiKey)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            TextField("射手网 API 密钥", text: $appSettings.shooterToken)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
        } footer: {
            Text("字幕服务由assrt.net提供；OpenSubtitles 服务账号每天提供 20 次下载额度。key 留空的来源显示「去配置」。")
        }
    }

    // MARK: 内容源（Phase C C2）

    private var contentSourceSection: some View {
        Section("内容源") {
            if contentManager.sources.isEmpty {
                Text("还没有内容源；添加 Alist / WebDAV 后可在首页浏览播放。")
                    .foregroundStyle(.secondary)
            }
            ForEach(contentManager.sources) { source in
                NavigationLink {
                    ContentSourceBrowserView(source: source)
                } label: {
                    HStack {
                        Label(source.name, systemImage: "externaldrive.connected.to.line.below")
                        Spacer()
                        Text(source.kind.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            #if os(iOS)
            NavigationLink {
                ContentSourceEditorView()
            } label: {
                Label("管理内容源", systemImage: "slider.horizontal.3")
            }
            #endif
        } footer: {
            Text("Strm 为内容源内的 .strm 文件形态：文件内容即播放地址，直接播放。")
        }
    }

    // MARK: TMDB（Phase C C4）

    private var tmdbSection: some View {
        Section("TMDB") {
            TextField("TMDB API key（v3 key 或 read token）", text: $appSettings.tmdbApiKey)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            Toggle("TMDB 首页", isOn: $appSettings.useTmdbHome)
            Picker("轮播数据源", selection: $appSettings.homeCarouselSource) {
                ForEach(HomeCarouselSource.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
        } footer: {
            Text("开启后首页将展示 TMDB 热门内容；轮播数据源即时生效（原语义「选择后次日生效」）。")
        }
    }

    // MARK: Trakt（Phase C C5）

    private var traktSection: some View {
        Section("Trakt") {
            // B+C 返工 #9：OAuth 应用凭据移入设置（去 trakt.tv/api/apps 注册），
            // 未填时设备码登录禁用。
            TextField("Client ID", text: $appSettings.traktClientID)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            TextField("Client Secret", text: $appSettings.traktClientSecret)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            Text("去 trakt.tv/api/apps 注册应用获取凭据（公开仓库不内置默认应用）")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                Image(systemName: appSettings.traktAccessToken.isEmpty ? "person.crop.circle" : "checkmark.circle.fill")
                    .foregroundStyle(appSettings.traktAccessToken.isEmpty ? .secondary : .green)
                Text(appSettings.traktAccessToken.isEmpty ? "未登录" : "已登录")
                Spacer()
            }
            if let code = traktDeviceCode {
                VStack(alignment: .leading, spacing: 6) {
                    Text("设备码：\(code.userCode)")
                        .font(.title3.bold().monospaced())
                    Link("打开验证页", destination: URL(string: code.verificationURL) ?? URL(string: "https://trakt.tv/activate")!)
                }
            }
            Button {
                Task { await startTraktLogin() }
            } label: {
                Text(traktDeviceCode == nil ? "设备码登录" : "重新获取设备码")
            }
            .disabled(appSettings.traktClientID.isEmpty || appSettings.traktClientSecret.isEmpty)
            if appSettings.traktClientID.isEmpty || appSettings.traktClientSecret.isEmpty {
                Text("请先填写 Client ID / Client Secret 再登录")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            HStack {
                TextField("手动粘贴 token（兜底）", text: $manualTraktToken)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
                Button("保存") {
                    guard !manualTraktToken.isEmpty else { return }
                    appSettings.traktAccessToken = manualTraktToken
                    manualTraktToken = ""
                    traktDeviceCode = nil
                    traktMessage = "Trakt 已登录"
                }
                .disabled(manualTraktToken.isEmpty)
            }
            if !appSettings.traktAccessToken.isEmpty {
                Button {
                    appSettings.traktAccessToken = ""
                    traktDeviceCode = nil
                    traktMessage = "Trakt 退出登录成功"
                } label: {
                    Text("退出登录")
                }
            }
            Toggle("Trakt 追剧日历", isOn: $appSettings.traktCalendarEnabled)
            if let traktMessage {
                Text(traktMessage).font(.footnote).foregroundStyle(.secondary)
            }
        } footer: {
            Text("设备码激活：显示设备码 → 验证页输入 → 自动取回 token（access/refresh 均存 Keychain）；与聚合历史互斥语义见「与 Trakt 追剧日历互斥」。")
        }
    }

    /// 设备码激活流：/oauth/device/code → 轮询 /oauth/device/token（最长 ~2 分钟）。
    private func startTraktLogin() async {
        traktMessage = nil
        do {
            // 返工 #9：凭据来自设置（不再用硬编码常量）。
            let client = TraktClient(clientID: appSettings.traktClientID,
                                     clientSecret: appSettings.traktClientSecret)
            let code = try await client.requestDeviceCode()
            traktDeviceCode = code
            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if let token = try? await client.pollDeviceToken(deviceCode: code.deviceCode),
                   !token.accessToken.isEmpty {
                    appSettings.traktAccessToken = token.accessToken
                    if let refresh = token.refreshToken {
                        appSettings.traktRefreshToken = refresh
                    }
                    traktDeviceCode = nil
                    traktMessage = "Trakt 登录成功"
                    return
                }
            }
            traktMessage = "设备码已过期，请重新获取（或手动粘贴 token）"
        } catch {
            traktMessage = error.localizedDescription
        }
    }

    // MARK: 动作

    private func restore() {
        isRestoring = true
        Task {
            defer { isRestoring = false }
            do {
                try await appState.purchaseService.restorePurchases()
                restoreMessage = "已解锁全部购买内容（LocalUnlockPurchaseService）"
            } catch {
                restoreMessage = error.localizedDescription
            }
        }
    }

    private static var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }
}

private extension URL {
    var hostString: String { host ?? "-" }
}
