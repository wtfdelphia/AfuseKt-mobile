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

    // batch2 G6 —— 云同步
    @State private var cloudBusy = false
    @State private var cloudMessage: String?
    @State private var showCloudDeleteConfirm = false

    // batch3 G10 —— TV 增强
    @ObservedObject private var tvSectionStore = TVSectionStore.shared
    /// G10（4c-0S）：配对码 + per-TV 共享密钥（TV 节配对 UI 数据源）。
    @ObservedObject private var pairingStore = PairingStore.shared
    @State private var pairingCodeInput = ""
    /// 已配对时「重新配对」展开输入（复审 🟡：清除/重配入口）。
    @State private var showPairInput = false
    /// 配对握手中（防重复点按）。
    @State private var pairingBusy = false
    /// 4c-0T 🔴 5：多 TV 发现时的配对目标选择（nil = 未选；单台自动）。
    @State private var selectedPairTVID: String?
    @State private var tvFontName = ""
    @State private var tvFontURL = ""
    @State private var tvMessage: String?

    private var entitlements: EntitlementStore { appState.entitlements }

    /// 默认倍速候选（与播放器 PlayerView.playbackRates 对齐）。
    private static let playbackRateOptions: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        NavigationView {
            Form {
                membershipSection
                playerSection
                #if os(iOS)
                // G8 首页节：仅 iOS（tvOS 首页是 TVHomeView，不受形态设置影响）。
                homeSection
                // G9 导航节：底部 tab 显隐/排序与启动首页（tvOS 无底部导航）。
                navigationSection
                // G6 云同步节：仅官方账号登录后可见（isLoggedIn 非 Observable——
                // 登录/退出后返回设置页下次进入刷新，与 AccountView 同语义）。
                if appState.accountService.isLoggedIn {
                    cloudSyncSection
                }
                #endif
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
                #if os(iOS)
                // G10 TV 增强节：栏目/字体/线路（经 G4 通道下发）。
                tvSection
                #endif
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
        Section {
            #if os(iOS)
            // G5：当前播放器（tvOS 无外部播放器，仅地址模式生效）。
            Picker("当前播放器", selection: $appSettings.preferredPlayer) {
                ForEach(PlayerChoice.allCases) { choice in
                    Text(choice.displayName).tag(choice)
                }
            }
            #endif
            Picker("播放地址模式", selection: $appSettings.streamAddressMode) {
                ForEach(StreamAddressMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            Picker("默认倍速", selection: $appSettings.defaultPlaybackRate) {
                ForEach(Self.playbackRateOptions, id: \.self) { rate in
                    Text(String(format: "×%.2g", rate)).tag(rate)
                }
            }
            Toggle("片头片尾跳过", isOn: $appSettings.skipIntroEnabled)
            // N1（GAP-ROUND2）：跳过时长可配置（strings.xml: start_end_time_title）。
            if appSettings.skipIntroEnabled {
                StepperSettingRow(range: 0...300, step: 5,
                                  title: { "跳过片头时长：\(Int($0)) 秒" },
                                  value: $appSettings.introSeconds)
                StepperSettingRow(range: 0...300, step: 5,
                                  title: { "跳过片尾时长：\(Int($0)) 秒" },
                                  value: $appSettings.outroSeconds)
            }
            Toggle("自动下一集", isOn: $appSettings.autoNextEpisode)
            Toggle("从头播放提示", isOn: $appSettings.promptPlayFromStart)
            #if os(iOS)
            Toggle("后台播放", isOn: $appSettings.backgroundPlayback)
            #endif
            Toggle("播放器截图", isOn: $appSettings.screenshotEnabled)
        } header: {
            Text("播放器")
        } footer: {
            Text("「从头播放提示」：上次播放接近结尾时询问是否从头播放，关闭后直接续播。片头片尾：打开跳过开关后才可以正常进行片头片尾跳过按钮或者自动跳转；片尾时长同时作为片尾提示条/自动下一集的剩余阈值。第三方播放器模式无播放记录；「原画（直出）」由服务器直出原文件不转码，大文件建议局域网使用。")
        }
    }

    // MARK: 首页（batch2 G8，iOS only）

    /// G8 首页形态与轮播细配（tvOS 首页是 TVHomeView，不消费这些设置）。
    private var homeSection: some View {
        Section {
            #if os(iOS)
            // G15：栏目管理入口（CustomSectionsEditorView 在 iOS 目录；
            // homeSection 本体双端编译——入口单独守卫）。
            NavigationLink {
                CustomSectionsEditorView()
            } label: {
                Label("栏目管理", systemImage: "rectangle.stack")
            }
            #endif
            Picker("首页形态", selection: $appSettings.homeMode) {
                ForEach(HomeMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            Toggle("轮播展示简介", isOn: $appSettings.carouselShowOverview)
            Toggle("隐藏首栏目标题", isOn: $appSettings.carouselHideFirstRowTitle)
            Toggle("降低轮播画质", isOn: $appSettings.carouselLowerQuality)
        } header: {
            Text("首页")
        } footer: {
            Text("「轮播展示简介」关闭后，轮播将不展示影视简介；媒体库首页 = 电影/电视剧分面横排；本地库首页当前以本地播放记录展示（退化实现，本地库 NFO 落地后替换）。")
        }
    }

    #if os(iOS)
    // MARK: 云同步（batch2 G6，iOS only）

    /// G6 云同步：APP 配置 + 资源库两类快照上传/拉取（资源库为 Pro 门控语义——
    /// strings.xml: vip_feature_library_sync「APP 配置云同步」/
    /// vip_feature_library_source_sync「资源库云同步」；本定制版 Pro 恒开，
    /// 锁形图标按 entitlements.isPro 预留）。
    private var cloudSyncSection: some View {
        Section {
            HStack {
                Text("上次同步")
                Spacer()
                Text(cloudLastSyncText)
                    .foregroundStyle(.secondary)
            }
            Button {
                Task { await uploadCloudSettings() }
            } label: {
                HStack {
                    if cloudBusy { ProgressView() }
                    Text("上传当前配置")
                }
            }
            Button {
                Task { await pullCloudSettings() }
            } label: {
                Text("拉取云端配置")
            }
            Button {
                Task { await uploadCloudLibrary() }
            } label: {
                HStack {
                    if !entitlements.isPro {
                        Image(systemName: "lock.fill")
                    }
                    Text("上传资源库")
                }
            }
            Button {
                Task { await pullCloudLibrary() }
            } label: {
                HStack {
                    if !entitlements.isPro {
                        Image(systemName: "lock.fill")
                    }
                    Text("拉取资源库")
                }
            }
            Button(role: .destructive) {
                showCloudDeleteConfirm = true
            } label: {
                Text("删除云端配置")
            }
            if let cloudMessage {
                Text(cloudMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("云同步")
        } footer: {
            Text("选择从云端同步配置或者上传当前配置；token 只存本机 Keychain、不进云端。⚠️ 一旦更改邮箱，所有云端配置都会失效，所有设备需要重新登录！云同步/官方账号依赖原厂服务器 attemptd.work（独立开发者），服务不可用时优雅降级，核心播放不受影响。")
        }
        .confirmationDialog("删除云端配置？", isPresented: $showCloudDeleteConfirm) {
            Button("删除", role: .destructive) {
                Task { await deleteCloudConfig() }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var cloudLastSyncText: String {
        guard let date = appSettings.lastCloudSync else { return "从未" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private var cloudService: CloudSyncService { CloudSyncService() }

    private func uploadCloudSettings() async {
        cloudBusy = true
        defer { cloudBusy = false }
        do {
            try await cloudService.upload(kind: .appSettings,
                                          payload: appSettings.exportSettingsSnapshot())
            appSettings.lastCloudSync = Date()
            cloudMessage = "配置已上传"
        } catch {
            cloudMessage = error.localizedDescription
        }
    }

    private func pullCloudSettings() async {
        cloudBusy = true
        defer { cloudBusy = false }
        do {
            guard let data = try await cloudService.fetch(kind: .appSettings) else {
                cloudMessage = "云端暂无配置，请先上传"
                return
            }
            try appSettings.importSettingsSnapshot(data)
            appSettings.lastCloudSync = Date()
            cloudMessage = "云端配置已合并到本机"
        } catch {
            cloudMessage = error.localizedDescription
        }
    }

    private func uploadCloudLibrary() async {
        cloudBusy = true
        defer { cloudBusy = false }
        do {
            let payload = try appState.serverManager.exportSnapshot()
            try await cloudService.upload(kind: .library, payload: payload)
            appSettings.lastCloudSync = Date()
            cloudMessage = "资源库已上传"
        } catch {
            cloudMessage = error.localizedDescription
        }
    }

    private func pullCloudLibrary() async {
        cloudBusy = true
        defer { cloudBusy = false }
        do {
            guard let data = try await cloudService.fetch(kind: .library) else {
                cloudMessage = "云端暂无资源库，请先上传"
                return
            }
            if let result = appState.serverManager.importSnapshot(data) {
                appSettings.lastCloudSync = Date()
                // strings.xml: library_sync_pull_result。
                cloudMessage = String(format: "已同步 %d 个资源库，从本机移除 %d 个",
                                      result.synced, result.removed)
            } else {
                // strings.xml: library_sync_invalid_data。
                cloudMessage = "云端资源库数据无效，已保留本地资源库"
            }
        } catch {
            cloudMessage = error.localizedDescription
        }
    }

    private func deleteCloudConfig() async {
        cloudBusy = true
        defer { cloudBusy = false }
        do {
            try await cloudService.delete(kind: .appSettings)
            // strings.xml: cloud_delete_success / cloud_delete_failed。
            cloudMessage = "云端配置删除成功"
        } catch {
            cloudMessage = "云端配置删除失败，请稍后重试（\(error.localizedDescription)）"
        }
    }

    // MARK: 导航（batch2 G9，iOS only）

    /// G9 APP 导航配置（strings.xml: app_home_config「APP导航配置」/
    /// app_home_config_tip「配置APP的底部导航栏目」）：勾选控制 tab 显隐；
    /// 首页与设置恒显（RootTabView pinned）。排序跟随注册表固定顺序
    /// （G9 验收只需显隐 + 启动落点，拖拽排序留后续）。
    /// 注：定义本体也要 #if os(iOS) 守卫——tvOS target 不编译
    /// Sources/iOS/RootTabView，裸引用会挂 tvOS 编译。
    private var navigationSection: some View {
        Section {
            ForEach(RootTabView.tabRegistry.filter { !$0.pinned }) { tab in
                Toggle(isOn: Binding(
                    get: { !appSettings.hiddenTabs.contains(tab.key) },
                    set: { shown in
                        var hidden = appSettings.hiddenTabs
                        if shown {
                            hidden.removeAll { $0 == tab.key }
                        } else if !hidden.contains(tab.key) {
                            hidden.append(tab.key)
                        }
                        appSettings.hiddenTabs = hidden
                    })) {
                    Label(tab.title, systemImage: tab.systemImage)
                }
            }
            Picker("启动首页", selection: $appSettings.launchTab) {
                ForEach(RootTabView.tabRegistry) { tab in
                    Text(tab.title).tag(tab.key)
                }
            }
        } header: {
            Text("APP 导航配置")
        } footer: {
            Text("首页与设置恒显；「启动首页」决定杀进程重进后的首屏落点。")
        }
    }
    // MARK: TV 增强（batch3 G10，iOS only）

    /// 4c-0T：已发现 TV 列表（多 TV 时用户选择配对目标——不取 first）。
    @ObservedObject private var sendHost = SendToTVHost.shared

    /// G10：TV 栏目显隐（App Group 同设备直读 + G4 通道跨设备下发）、
    /// 字幕字体 URL 下发（TV 端下载存 App Group）、线路同步（Pro）。
    /// 原版「TV 显示二维码 → 手机扫码输入」简化为手机端直填下发
    /// （4c-0 反转后为 TV listener + 手机 POST 单通道，注释即取舍）；
    /// 4c-0S：码只在 TV 屏幕显示、手机手动输入（TXT 不带码，防劫持），
    /// ECDH 密钥协商 + per-TV 存钥（PairingStore）。

    /// G10 配对签名通道（6 位配对码 → ECDH/HKDF 共享密钥 → 逐载荷 HMAC）——
    /// 4c-0 上线、4c-0S 安全重构：TXT 不带码（防同网伪服务劫持），码只在 TV
    /// 屏幕显示、手机手动输入；密钥按 TV 身份分开存（多 TV 互不抢）；字体/线路
    /// 入口保持启用（接收端 .font/.lines 已恢复）。
    private static let g10PairingReady = true

    private var tvSection: some View {
        Section {
            // G10（4c-0S）：配对状态 + 手动输入——TXT 不带码（防劫持），码只在
            // TV 首页显示；密钥按 TV 身份分开存（多台 TV 互不抢）。
            ForEach(pairingStore.pairedTVs, id: \.self) { tvID in
                HStack {
                    Label("已配对", systemImage: "checkmark.seal.fill")
                    Text(String(tvID.prefix(8)))
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("清除") {
                        pairingStore.unpair(tvID)
                        showPairInput = false
                        tvMessage = "已解除该 TV 配对。"
                    }
                    .font(.footnote)
                }
            }
            if pairingStore.pairedTVs.count > 1 {
                Button("清除全部配对") {
                    pairingStore.clearAll()
                    showPairInput = false
                    tvMessage = "已清除全部配对。"
                }
                .font(.footnote)
            }
            if pairingStore.pairedTVs.isEmpty || showPairInput {
                Text("在 TV 上按「配对新手机」，读取 2 分钟内显示的 6 位配对码输入；码只参与密钥推导不上线，TV 弹层显示指纹，遥控器按「允许」完成配对。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                TextField("配对码（6 位数字）", text: $pairingCodeInput)
                    .keyboardType(.numberPad)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                // 4c-0T 🔴 5：发现多台 TV 时由用户选择配对哪一台（不取 first）。
                if sendHost.discoveredTVs.count > 1 {
                    Picker("配对哪一台", selection: $selectedPairTVID) {
                        Text("请选择 TV").tag(String?.none)
                        ForEach(sendHost.discoveredTVs) { tv in
                            Text("TV \(String(tv.tvID.prefix(8)))").tag(String?(tv.tvID))
                        }
                    }
                }
                HStack {
                    Button {
                        pairWithTV()
                    } label: {
                        Text("配对")
                    }
                    .disabled(pairingCodeInput.trimmingCharacters(in: .whitespaces).count != 6
                              || pairingBusy)
                    if pairingBusy {
                        ProgressView()
                    }
                    if showPairInput {
                        Button("收起") {
                            showPairInput = false
                        }
                        .font(.footnote)
                    }
                }
                if pairingBusy {
                    // 🔴 4：手机显示与 TV 弹层同一指纹——比对一致才按「允许」。
                    if let fingerprint = sendHost.pendingPairFingerprint {
                        Text("指纹 \(fingerprint)——请与 TV 屏幕比对一致后，在 TV 遥控器上按「允许」。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("等待 TV 确认——请在 TV 遥控器上核对指纹后按「允许」。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Button("重新配对") {
                    showPairInput = true
                }
            }
            ForEach(TVSectionStore.registry) { section in
                Toggle(isOn: Binding(
                    get: { tvSectionStore.isVisible(section.key) },
                    set: { tvSectionStore.setVisible(section.key, $0) })) {
                    Label(section.title, systemImage: section.systemImage)
                }
            }
            Button {
                sendSectionsToTV()
            } label: {
                Text("发送栏目到 TV")
            }
            if Self.g10PairingReady {
                TextField("字体名称", text: $tvFontName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("字体 URL（ttf / otf）", text: $tvFontURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Button {
                    sendFontToTV()
                } label: {
                    Text("发送字体到 TV")
                }
                .disabled(tvFontName.trimmingCharacters(in: .whitespaces).isEmpty
                          || tvFontURL.trimmingCharacters(in: .whitespaces).isEmpty)
                Button {
                    syncLinesToTV()
                } label: {
                    HStack {
                        if !entitlements.isPro {
                            Image(systemName: "lock.fill")
                        }
                        Text("同步线路到 TV")
                    }
                }
            }
            if let tvMessage {
                Text(tvMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("TV 增强")
        } footer: {
            Text("栏目经局域网通道下发，TV 首页即时生效；配对走 Curve25519 ECDH 证明握手——码只参与密钥推导不上线，TV 指纹确认后存钥，密钥按 TV 分开存并固定公钥，防同网误劫持；字体文件名与线路均按签名载荷应用（线路仅同服务器 ID 生效）；多端线路同步需要 Pro 会员。")
        }
    }

    /// 4c-0T：与选定的已发现 TV 配对——证明握手（码不上线）+ TV 指纹确认；
    /// 多台已发现 TV 时由用户选择配对哪一台（🔴 5，不取 first）。
    private func pairWithTV() {
        let input = pairingCodeInput.trimmingCharacters(in: .whitespaces)
        guard input.count == 6, input.allSatisfy(\.isNumber) else {
            tvMessage = "配对码为 6 位数字，请核对 TV 上显示的配对码。"
            return
        }
        let discovered = sendHost.discoveredTVs
        guard !discovered.isEmpty else {
            tvMessage = "未发现 TV。请确认手机和 TV 在同一局域网，TV 已打开。"
            return
        }
        let tv: DiscoveredTV
        if discovered.count == 1 {
            tv = discovered[0]
        } else if let selectedID = selectedPairTVID,
                  let match = discovered.first(where: { $0.tvID == selectedID }) {
            tv = match
        } else {
            tvMessage = "发现多台 TV，请选择要配对的那一台。"
            return
        }
        pairingBusy = true
        Task {
            let paired = await sendHost.pair(tv: tv, code: input)
            pairingBusy = false
            if paired {
                pairingCodeInput = ""
                selectedPairTVID = nil
                showPairInput = false
                tvMessage = "配对成功——TV 指纹已确认，密钥按该 TV 单独保存。"
            } else {
                tvMessage = sendHost.lastDeliveryError
                    ?? "配对失败。请确认手机和 TV 在同一局域网。"
            }
        }
    }

    private func sendSectionsToTV() {
        let payload = TVControlPayload(kind: .sections,
                                       visibleSections: tvSectionStore.visibleKeys)
        // 4c-0S：async 应答驱动——TV 401/400 时提示原因（lastDeliveryError）。
        Task {
            let sent = await SendToTVHost.shared.sendControl(payload)
            tvMessage = sent
                ? String(format: "已发送 %d 个自定义栏目到 TV",
                           tvSectionStore.visibleKeys.count)
                : (SendToTVHost.shared.lastDeliveryError
                    ?? "发送失败。请确认手机和 TV 在同一局域网，并重新打开 TV 的导入二维码。")
        }
    }

    private func sendFontToTV() {
        let payload = TVControlPayload(kind: .font,
                                       fontName: tvFontName.trimmingCharacters(in: .whitespaces),
                                       fontURL: tvFontURL.trimmingCharacters(in: .whitespaces))
        Task {
            let sent = await SendToTVHost.shared.sendControl(payload)
            tvMessage = sent
                ? "字体已发送，TV 端将自动下载"
                : (SendToTVHost.shared.lastDeliveryError
                    ?? "发送失败。请确认手机和 TV 在同一局域网。")
        }
    }

    private func syncLinesToTV() {
        guard let config = appState.serverConfig else {
            tvMessage = "未配置服务器"
            return
        }
        let payload = TVControlPayload(kind: .lines,
                                       serverName: config.name,
                                       lines: config.lines,
                                       serverID: config.id.uuidString)
        Task {
            let sent = await SendToTVHost.shared.sendControl(payload)
            tvMessage = sent
                ? "线路已发送到 TV（\(config.lines.count) 条）"
                : (SendToTVHost.shared.lastDeliveryError
                    ?? "发送失败。请确认手机和 TV 在同一局域网。")
        }
    }
    #endif

    // MARK: 字幕

    private var subtitleSection: some View {
        Section {
            NumericSettingRow(range: 0.5...3.0, step: 0.1,
                              title: { "默认字幕大小：×\(String(format: "%.1f", $0))" },
                              value: $appSettings.subtitleSize)
            NumericSettingRow(range: -10...10, step: 0.5,
                              title: { String(format: "默认字幕延迟：%.1f 秒", $0) },
                              value: $appSettings.subtitleDelay)
            Toggle("字幕记忆", isOn: $appSettings.subtitleMemoryEnabled)
            // N3（GAP-ROUND2）：首选字幕语言（strings.xml: first_sub_lan）。
            Picker("首选字幕语言", selection: $appSettings.defaultSubtitleLanguage) {
                Text("自动").tag("")
                Text("中文").tag("zh")
                Text("英语").tag("en")
                Text("日语").tag("ja")
                Text("韩语").tag("ko")
            }
            Picker("默认 ASS 覆盖模式", selection: $appSettings.assOverrideMode) {
                ForEach(AssOverrideMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
        } header: {
            Text("字幕")
        } footer: {
            Text("开启字幕记忆后，影片或季已保存的大小优先（记忆轨优先于首选语言）。选择语言后会在播放页优先选择匹配字幕；自动会沿用当前选轨逻辑。ASS/SSA 通常使用字幕自带样式；force 可使用所选字体，strip 仅保留文本。")
        }
    }

    // MARK: 弹幕

    private var danmakuSection: some View {
        Section {
            Toggle("弹幕总开关", isOn: $appSettings.danmakuEnabled)
            if appSettings.danmakuEnabled {
                NumericSettingRow(range: 0.3...3.0, step: 0.1,
                                  title: { "弹幕速度：×\(String(format: "%.1f", $0))" },
                                  value: $appSettings.danmakuSpeed)
                NumericSettingRow(range: 0.5...2.5, step: 0.1,
                                  title: { "弹幕大小：×\(String(format: "%.1f", $0))" },
                                  value: $appSettings.danmakuSize)
                NumericSettingRow(range: 0.2...1.0, step: 0.05,
                                  title: { "弹幕透明度：\(Int($0 * 100))%" },
                                  value: $appSettings.danmakuOpacity)
                Toggle("顶部弹幕", isOn: $appSettings.danmakuShowTop)
                TextField("屏蔽词（逗号分隔）", text: $appSettings.danmakuBlockWords)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
                // batch4 G14：在线弹幕 API（URL 模板列表，优先级 = 数组序）。
                NavigationLink {
                    DanmakuAPIEditorView()
                } label: {
                    HStack {
                        Text("弹幕API")
                        Spacer()
                        if !appSettings.danmakuAPIs.isEmpty {
                            Text("\(appSettings.danmakuAPIs.count) 个")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            Text("弹幕")
        } footer: {
            Text("弹幕来自在线 API 或本地导入（详情页「导入弹幕」，支持 .json / .xml）；在线命中优先、本地兜底；tvOS 端默认关闭。")
        }
    }

    // MARK: 外观

    private var appearanceSection: some View {
        Section {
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
            #if os(iOS)
            // G17 应用图标切换（setAlternateIconName；Resources/ PNG + CFBundleAlternateIcons）。
            Picker("应用图标", selection: $appSettings.appIconName) {
                Text("默认").tag("")
                Text("深色").tag("AppIconDark")
                Text("金色").tag("AppIconGold")
            }
            // G17 主题视频（iOS 首页背景循环静音视频；空 = 无背景）。
            TextField("主题视频 URL（可留空）", text: $appSettings.themeVideoURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            #endif
        } header: {
            Text("外观")
        } footer: {
            Text("深色优先配色跟随系统；玻璃 UI 关闭后毛玻璃容器降级为半透明纯色；主题视频为首页背景（加载失败自动退化为静态背景）。")
        }
    }

    // MARK: 资源库

    private var librarySection: some View {
        Section {
            Toggle("默认网格布局", isOn: $appSettings.libraryGridLayout)
            Toggle("封面评分标识", isOn: $appSettings.ratingBadgeEnabled)
            Toggle("优先展示艺术图", isOn: $appSettings.preferArtwork)
        } header: {
            Text("资源库")
        } footer: {
            Text("「优先展示艺术图」开启后优先使用艺术图，没有则使用名称 Logo（当前以海报接口为准，接入点见 PosterCell）。")
        }
    }

    // MARK: 网络

    private var networkSection: some View {
        Section {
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
        } header: {
            Text("网络")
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
        Section {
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
        } header: {
            Text("在线字幕")
        } footer: {
            Text("字幕服务由assrt.net提供；OpenSubtitles 服务账号每天提供 20 次下载额度。key 留空的来源显示「去配置」。")
        }
    }

    // MARK: 内容源（Phase C C2）

    private var contentSourceSection: some View {
        Section {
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
        } header: {
            Text("内容源")
        } footer: {
            Text("Strm 为内容源内的 .strm 文件形态：文件内容即播放地址，直接播放。")
        }
    }

    // MARK: TMDB（Phase C C4）

    private var tmdbSection: some View {
        Section {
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
            // N2（GAP-ROUND2）：详情页外部平台评分（TMDB + Trakt 两源）。
            Toggle("详情页展示平台评分", isOn: $appSettings.showExternalRatings)
        } header: {
            Text("TMDB")
        } footer: {
            Text("开启后首页将展示 TMDB 热门内容；轮播数据源即时生效（原语义「选择后次日生效」）。「详情页展示平台评分」在简介下方展示 TMDB 与 Trakt 观众评分（两源皆无评分时整行隐藏）。")
        }
    }

    // MARK: Trakt（Phase C C5）

    private var traktSection: some View {
        Section {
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
                    .foregroundStyle(appSettings.traktAccessToken.isEmpty
                                     ? AnyShapeStyle(.secondary)
                                     : AnyShapeStyle(.green))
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
            // batch4 G16：推送开关（历史 >80% 进度停止时推送；评分走详情页入口）。
            Toggle("Trakt 历史推送", isOn: $appSettings.traktSyncEnabled)
            Toggle("Trakt 评分推送", isOn: $appSettings.traktRatingSyncEnabled)
            if let traktMessage {
                Text(traktMessage).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Trakt")
        } footer: {
            Text("Trakt 同步：同步观看历史与播放进度。播放进度超过 80% 停止时自动推送历史；评分在详情页推送。设备码激活：显示设备码 → 验证页输入 → 自动取回 token（access/refresh 均存 Keychain）；与聚合历史互斥语义见「与 Trakt 追剧日历互斥」。")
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

// MARK: 数值设置行（双端控件）

/// 数值调整行：iOS 用 Slider + 标签；tvOS 上 Slider/Stepper/Menu（17+）
/// 均不可用 → 退化为 −/+ 按钮（聚焦遥控可选，同 step 步进）。
private struct NumericSettingRow: View {
    let range: ClosedRange<Double>
    let step: Double
    let title: (Double) -> String
    @Binding var value: Double

    var body: some View {
        #if os(iOS)
        VStack(alignment: .leading) {
            Text(title(value))
            Slider(value: $value, in: range, step: step)
        }
        #else
        HStack {
            Text(title(value))
            Spacer()
            Button { value = max(range.lowerBound, value - step) } label: {
                Image(systemName: "minus.circle.fill")
            }
            Button { value = min(range.upperBound, value + step) } label: {
                Image(systemName: "plus.circle.fill")
            }
        }
        #endif
    }
}

/// 时长步进行：iOS 用 Stepper；tvOS 退化为 −/+ 按钮（同 step 步进，聚焦遥控可选）。
private struct StepperSettingRow: View {
    let range: ClosedRange<Double>
    let step: Double
    let title: (Double) -> String
    @Binding var value: Double

    var body: some View {
        #if os(iOS)
        Stepper(value: $value, in: range, step: step) {
            Text(title(value))
        }
        #else
        HStack {
            Text(title(value))
            Spacer()
            Button { value = max(range.lowerBound, value - step) } label: {
                Image(systemName: "minus.circle.fill")
            }
            Button { value = min(range.upperBound, value + step) } label: {
                Image(systemName: "plus.circle.fill")
            }
        }
        #endif
    }
}
