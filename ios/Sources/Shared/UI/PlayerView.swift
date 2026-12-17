import SwiftUI
import AVKit
#if os(iOS)
import UIKit
import CoreImage
#endif

/// 播放器（Phase B 增强版）。
///
/// - 播放内核：iOS 用 AVPlayerLayer 承载（画中画 / 截图需要 layer）；tvOS 沿用 AVKit VideoPlayer。
/// - 倍速：0.5–2.0 菜单（tvOS 16 无 Menu → 循环切换按钮），`player.defaultRate` 实现。
/// - 手势（iOS）：双击左右半屏快进退 10s、长按 2x 快进、双指缩放（videoScale）。
/// - 音轨/字幕真切换：AVAsset mediaSelectionGroup（playsAudible / legible）枚举 + select；
///   拿不到 group 时回退到 audioTracks/subtitleTracks 占位骨架。
/// - 字幕大小/延迟：AVPlayer 无公开 text style API——记录到设置 + SubtitleMemoryStore，
///   接入点注释见 selectSubtitle / 设置页说明。
/// - 定时关闭：15/30/60/90 分钟，到点暂停。
/// - 下一集/上一集：episodeQueue（DetailView 选集传入）+ 片尾提示条 + 自动下一集开关。
/// - 从头播放询问：续播位置 >95% 时询问（strings.xml: resume_near_end_title）。
/// - 续播记忆：WatchHistoryStore.positionSeconds，起播后 seek。
/// - 后台播放（iOS）：AVAudioSession .playback；画中画失败降级为纯后台音频。
/// - 截图（iOS）：AVPlayerItemVideoOutput copyPixelBuffer → 相册。
/// - 弹幕：DanmakuOverlay（AppSettings 联动）。
/// - 进度上报（定制点 4）保留：定时上报 + 停止上报 + WriteBridge 记录。
struct PlayerView: View {
    let item: EmbyItem
    /// 选集队列（DetailView 选集 UI / TVHomeView 传入）：上一集/下一集 + 片尾自动播放。
    var episodeQueue: [EmbyItem] = []
    /// 直链播放（Phase C C2 内容源）：非 nil 时忽略 streamingURL，直接播该地址
    /// （Alist /d、WebDAV、Strm 内容 URL）。
    var directStreamURL: URL? = nil
    /// 直链播放请求头（B+C 返工 #11：WebDAV Basic 认证经
    /// AVURLAsset HTTPHeaderFields 注入，不再拼进 URL）。
    var directStreamHeaders: [String: String] = [:]

    @EnvironmentObject private var appState: AppState
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var danmakuStore = DanmakuStore.shared

    @State private var player = AVPlayer()
    @State private var currentEpisode: EmbyItem
    @State private var isPlaying = false
    @State private var message: String?

    // 倍速 / 手势
    @State private var currentRate: Double = 1.0
    @State private var rateBeforeBoost: Double?
    @State private var videoScale: CGFloat = 1.0
    @State private var baseScale: CGFloat = 1.0
    @State private var viewSize: CGSize = .zero
    @State private var isDragging = false
    @State private var dragTranslation: CGSize = .zero
    @State private var boostWork: DispatchWorkItem?

    // 续播 / 选集 / 定时
    @State private var resumePosition: Double = 0
    @State private var resumeApplied = false
    @State private var showResumePrompt = false
    @State private var sleepTimerMinutes: Int?
    @State private var sleepDeadline: Date?
    @State private var nextEpisodeHint: EmbyItem?
    @State private var autoNextTriggered = false
    /// 在线字幕搜索（Phase C C3：SubtitleSearchView 入口）。
    @State private var showSubtitleSearch = false

    // 真实音轨/字幕（AVMediaSelectionGroup）
    @State private var audioOptions: [RealTrackOption] = []
    @State private var subtitleOptions: [RealTrackOption] = []
    @State private var selectedAudioLabel = "自动"
    @State private var selectedSubtitleLabel = "关闭"
    @State private var trackOptionsLoaded = false
    @State private var subtitleMemoryApplied = false
    /// N3 首选字幕语言已应用标志（轨道加载完成后触发一次，防重复）。
    @State private var preferredSubtitleApplied = false

    // 上报
    @State private var lastReportedSeconds: Double = 0

    // 在线弹幕（batch4 G14）：本会话命中的在线结果（缓存/请求）；空 = 回落本地导入。
    @State private var onlineDanmaku: [DanmakuComment] = []

    #if os(iOS)
    @State private var videoOutput: AVPlayerItemVideoOutput?
    @State private var pipHost: PlayerLayerUIView?
    @State private var pipController: AVPictureInPictureController?
    #endif

    private let reportTicker = Timer.publish(every: 15, on: .main, in: .common).autoconnect()
    private let controlTicker = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    /// 倍速档位（strings.xml: default_play_speed / speed_2_tip）。
    private static let playbackRates: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
    /// 定时关闭档位（分钟；strings.xml: auto_shutdown）。
    private static let sleepOptions: [Int] = [15, 30, 60, 90]

    struct MediaTrack: Identifiable, Hashable {
        var id: String
        var label: String
    }

    /// 真实媒体选择项（AVMediaSelectionOption 包装）。
    struct RealTrackOption: Identifiable {
        let id: String
        let label: String
        let option: AVMediaSelectionOption
    }

    private var flags: FeatureFlags { appState.featureFlags }

    // MARK: 第三方播放器 / 地址模式（batch2 G5）

    /// G5：第三方播放器模式（iOS only；直链模式保持内建播放——内容源 URL
    /// 交给外部播放器意义不大，且 ShareLink 只承载服务器地址）。
    /// tvOS 恒 false：TV 无外部播放器，仅地址模式生效。
    private var isExternalPlayer: Bool {
        #if os(iOS)
        return settings.preferredPlayer != .embedded && directStreamURL == nil
        #else
        return false
        #endif
    }

    /// 外部播放器的播放地址（按设置的地址模式构造：原画直出 / 转码 HLS）。
    private var externalStreamURL: URL? {
        guard let client = appState.makeClient() else { return nil }
        return client.streamURL(itemID: currentEpisode.id, mode: settings.streamAddressMode)
    }

    /// 占位骨架（mediaSelectionGroup 拿不到时的回退 UI）。
    private var audioTracks: [MediaTrack] = [
        MediaTrack(id: "auto", label: "自动"),
        MediaTrack(id: "zh", label: "国语"),
        MediaTrack(id: "en", label: "英语"),
    ]
    private var subtitleTracks: [MediaTrack] = [
        MediaTrack(id: "off", label: "关闭"),
        MediaTrack(id: "zh", label: "简体中文"),
        MediaTrack(id: "en", label: "English"),
    ]

    init(item: EmbyItem,
         episodeQueue: [EmbyItem] = [],
         directStreamURL: URL? = nil,
         directStreamHeaders: [String: String] = [:]) {
        self.item = item
        self.episodeQueue = episodeQueue
        self.directStreamURL = directStreamURL
        self.directStreamHeaders = directStreamHeaders
        _currentEpisode = State(initialValue: item)
    }

    var body: some View {
        Group {
            #if os(iOS)
            if isExternalPlayer {
                externalPlayerPanel
            } else {
                videoLayer
            }
            #else
            // tvOS 无外部播放器：恒内建（isExternalPlayer 亦恒 false）。
            videoLayer
            #endif
        }
        .scaleEffect(videoScale)
            .ignoresSafeArea()
            .overlay(danmakuLayer)
            .overlay(speedIndicator, alignment: .topLeading)
            .overlay(alignment: .topTrailing) {
                trackMenu
                    .padding(.trailing, 16)
                    .padding(.top, 8)
            }
            .overlay(alignment: .bottom) {
                bottomOverlay
            }
            .background(sizeReader)
            #if os(iOS)
            .gesture(playerGestures)
            // P-d（GAP-ROUND2 §3）：手势区无障碍提示。
            .accessibilityHint("双击左右半屏快进快退，长按二倍速快进，双指捏合缩放画面")
            #endif
            .navigationTitle(currentEpisode.name)
            .onAppear { startPlayback() }
            .onDisappear { reportStopped() }
            .onReceive(reportTicker) { _ in reportProgress(detail: "定时上报") }
            .onReceive(controlTicker) { _ in controlTick() }
            .alert("上次播放已接近结尾", isPresented: $showResumePrompt) {
                Button("从头播放") { seek(to: 0) }
                Button("继续播放") { seek(to: resumePosition) }
                Button("不再询问") {
                    settings.promptPlayFromStart = false
                    seek(to: resumePosition)
                }
            } message: {
                Text("从 \(formattedTime(resumePosition)) 继续，还是从头播放？")
            }
            .sheet(isPresented: $showSubtitleSearch) {
                SubtitleSearchView(item: currentEpisode)
            }
            .task(id: message) {
                guard message != nil else { return }
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if !Task.isCancelled { message = nil }
            }
            // G14 在线弹幕：换集重载（缓存优先，未命中按 API 序请求）。
            .task(id: currentEpisode.id) {
                onlineDanmaku = []
                await loadOnlineDanmaku()
            }
    }

    // MARK: 视频层

    #if os(iOS)
    /// G5 第三方播放器面板（strings.xml: go_other_player「使用第三方播放器」+
    /// setting_third_party_player_tip「默认使用第三方播放器，无播放记录」）。
    /// iOS 无 VLC/Infuse URL scheme 公开约定 → 用 ShareLink 把播放地址交给
    /// 外部播放器（两者均支持「通过链接打开」）；「返回内建播放器」即改回设置。
    private var externalPlayerPanel: some View {
        VStack(spacing: 16) {
            Text(currentEpisode.name)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
            Text("使用第三方播放器，无播放记录")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let url = externalStreamURL {
                ShareLink(item: url) {
                    Label("用 \(settings.preferredPlayer.displayName) 打开",
                          systemImage: "square.and.arrow.up")
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                Text(url.absoluteString)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.center)
            } else {
                Text("无法构造播放地址（缺少服务器配置）")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button("返回内建播放器") {
                settings.preferredPlayer = .embedded
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    #endif

    @ViewBuilder
    private var videoLayer: some View {
        #if os(iOS)
        // iOS：AVPlayerLayer 承载（PiP / 截图需要 layer；纯 SwiftUI 手势盖在其上）。
        EmbyPlayerLayerView(player: player) { view in
            pipHost = view
        }
        #else
        VideoPlayer(player: player)
        #endif
    }

    @ViewBuilder
    private var danmakuLayer: some View {
        // G14：在线弹幕优先（缓存或本会话命中），本地导入兜底。
        let comments = onlineDanmaku.isEmpty
            ? danmakuStore.comments(for: currentEpisode.id)
            : onlineDanmaku
        DanmakuOverlay(comments: comments) {
            currentSeconds()
        }
    }

    // MARK: 在线弹幕（batch4 G14）

    /// 在线弹幕加载：缓存命中直接用；否则按 AppSettings.danmakuAPIs 顺序请求，
    /// 第一个成功即写在线缓存（独立键，不覆盖本地导入）。失败静默不打断播放。
    private func loadOnlineDanmaku() async {
        guard settings.danmakuEnabled else { return }
        let sources = settings.danmakuAPIs
        guard !sources.isEmpty else { return }
        let cached = danmakuStore.onlineComments(for: currentEpisode.id)
        if !cached.isEmpty {
            onlineDanmaku = cached
            return
        }
        do {
            let result = try await DanmakuAPIService.fetch(sources: sources, item: currentEpisode)
            guard !Task.isCancelled else { return }
            // 上限截断（renderLimit 已有；超出部分 DanmakuOverlay 渲染时也会截）。
            let comments = Array(result.comments.prefix(DanmakuStore.renderLimit))
            danmakuStore.saveOnline(comments, for: currentEpisode.id)
            onlineDanmaku = comments
            // strings.xml: danmaku_match「从 %1$s 匹配到 %2$d 条弹幕」
            message = "从 \(result.source.name) 匹配到 \(comments.count) 条弹幕"
        } catch {
            // 静默：不打断播放（PLAN §2 G14 边界）。
        }
    }

    private var sizeReader: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { viewSize = proxy.size }
                .onChange(of: proxy.size) { newSize in viewSize = newSize }
        }
    }

    // MARK: 倍速指示

    @ViewBuilder
    private var speedIndicator: some View {
        if currentRate != 1.0 {
            Text(String(format: "倍速播放中 ×%.2g", currentRate))
                .font(.caption)
                .padding(6)
                .background(.thinMaterial, in: Capsule())
                .padding(.leading, 16)
                .padding(.top, 8)
        }
    }

    // MARK: 底部控制条

    @ViewBuilder
    private var bottomOverlay: some View {
        VStack(spacing: 8) {
            if let hint = nextEpisodeHint {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("即将播放下一集").font(.caption2).foregroundStyle(.secondary)
                        Text(hint.name).font(.footnote).lineLimit(1)
                    }
                    Spacer()
                    Button("立即播放") {
                        play(hint)
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        nextEpisodeHint = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                }
                .padding(10)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)
            }
            if let message {
                Text(message)
                    .font(.footnote)
                    .padding(8)
                    .background(.thinMaterial, in: Capsule())
            }
            controlBar
                .padding(.horizontal)
                .padding(.bottom, 10)
        }
    }

    private var controlBar: some View {
        HStack(spacing: 14) {
            if let previous = previousEpisode {
                Button {
                    play(previous)
                } label: {
                    Image(systemName: "backward.fill")
                }
                .accessibilityLabel("上一集")
            }
            Button {
                togglePlayPause()
            } label: {
                Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.largeTitle)
            }
            if let next = nextEpisode {
                Button {
                    play(next)
                } label: {
                    Image(systemName: "forward.fill")
                }
                .accessibilityLabel("下一集")
            }
            Button {
                seek(by: -10)
            } label: {
                Image(systemName: "gobackward.10")
            }
            .accessibilityLabel("后退 10 秒")
            Button {
                seek(by: 10)
            } label: {
                Image(systemName: "goforward.10")
            }
            .accessibilityLabel("前进 10 秒")

            Spacer(minLength: 4)

            Button {
                downloadCurrent()
            } label: {
                Image(systemName: "arrow.down.circle")
            }
            .accessibilityLabel("下载")

            if let minutes = sleepTimerMinutes {
                Text("定时 \(minutes) 分")
                    .font(.caption2)
                    .padding(5)
                    .background(.thinMaterial, in: Capsule())
            }
        }
        .font(.title3)
        .padding(10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: 侧边菜单（音轨/字幕/倍速/定时/PRO）

    @ViewBuilder
    private var trackMenu: some View {
        if #available(tvOS 17, *) {
            menuContent
        } else {
            // tvOS 16 无 SwiftUI Menu：降级为循环切换按钮。
            legacyTrackMenu
        }
    }

    // Menu 需要 tvOS 17：属性本体也要标 @available，
    // 否则属性体仍按部署目标（tvOS 16）检查而报错。
    @available(tvOS 17, *)
    private var menuContent: some View {
        Menu {
            Section("倍速") {
                ForEach(Self.playbackRates, id: \.self) { rate in
                    Button {
                        setRate(rate)
                    } label: {
                        if rate == currentRate {
                            Label(rateLabel(rate), systemImage: "checkmark")
                        } else {
                            Text(rateLabel(rate))
                        }
                    }
                }
            }
            Section("音轨") {
                if audioOptions.isEmpty {
                    // 回退骨架：流未提供 mediaSelectionGroup 时展示占位。
                    ForEach(audioTracks) { track in
                        Text(track.label)
                    }
                } else {
                    ForEach(audioOptions) { option in
                        Button {
                            selectAudio(option)
                        } label: {
                            if option.label == selectedAudioLabel {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                }
            }
            Section("字幕") {
                if subtitleOptions.isEmpty {
                    ForEach(subtitleTracks) { track in
                        Text(track.label)
                    }
                } else {
                    ForEach(subtitleOptions) { option in
                        Button {
                            selectSubtitle(option)
                        } label: {
                            if option.label == selectedSubtitleLabel {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                }
                // 字幕大小/延迟接入点：AVPlayer 无公开 text style API，
                // 当前按设置记录（AppSettings.subtitleSize/subtitleDelay），
                // 待接 AVPlayerItem(textStyleRenderer:) 或字幕渲染层时生效。
                Text("大小 ×\(String(format: "%.1f", settings.subtitleSize)) · 延迟 \(Int(settings.subtitleDelay))s（见设置）")
            }
            Section("定时关闭") {
                Button {
                    setSleepTimer(nil)
                } label: {
                    if sleepTimerMinutes == nil {
                        Label("关闭", systemImage: "checkmark")
                    } else {
                        Text("关闭")
                    }
                }
                ForEach(Self.sleepOptions, id: \.self) { minutes in
                    Button {
                        setSleepTimer(minutes)
                    } label: {
                        if sleepTimerMinutes == minutes {
                            Label("\(minutes) 分钟", systemImage: "checkmark")
                        } else {
                            Text("\(minutes) 分钟")
                        }
                    }
                }
            }
            if flags.introSkip {
                Section("PRO") {
                    Button {
                        skipIntro()
                    } label: {
                        Label("跳过片头", systemImage: "forward.fill")
                    }
                    Button {
                        reportProgress(detail: "手动上报")
                    } label: {
                        Label("上报进度", systemImage: "clock.arrow.circlepath")
                    }
                }
            }
            #if os(iOS)
            if settings.screenshotEnabled {
                Section {
                    Button {
                        captureScreenshot()
                    } label: {
                        Label("截图", systemImage: "camera")
                    }
                }
            }
            #endif
            Section("在线字幕") {
                Button {
                    showSubtitleSearch = true
                } label: {
                    Label("在线字幕…", systemImage: "captions.bubble")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle.fill")
                .font(.title2)
                .padding(8)
                .background(.thinMaterial, in: Circle())
        }
    }

    /// tvOS 16 降级：按钮直接循环切换（音轨/字幕为骨架占位，倍速/定时为真切换）。
    private var legacyTrackMenu: some View {
        VStack(alignment: .trailing, spacing: 8) {
            Button {
                cyclePlaybackRate()
            } label: {
                Label(rateLabel(currentRate), systemImage: "speedometer")
            }
            Button {
                cycleSleepTimer()
            } label: {
                Label(sleepTimerMinutes.map { "定时 \($0) 分" } ?? "定时关闭",
                      systemImage: "moon.zzz")
            }
            if flags.introSkip {
                Button(action: skipIntro) {
                    Label("跳过片头", systemImage: "forward.fill")
                }
                Button {
                    reportProgress(detail: "手动上报")
                } label: {
                    Label("上报进度", systemImage: "clock.arrow.circlepath")
                }
            }
            Button {
                downloadCurrent()
            } label: {
                Label("下载", systemImage: "arrow.down.circle")
            }
            Button {
                showSubtitleSearch = true
            } label: {
                Label("在线字幕", systemImage: "captions.bubble")
            }
        }
        .font(.footnote)
        .labelStyle(.titleOnly)
        .padding(10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: 手势（iOS）

    #if os(iOS)
    private var playerGestures: some Gesture {
        // 双击：左半屏退 10s / 右半屏进 10s。
        let doubleTap = SpatialTapGesture(count: 2, coordinateSpace: .local)
            .onEnded { value in
                let half = viewSize.width / 2
                if value.location.x < half {
                    seek(by: -10)
                } else {
                    seek(by: 10)
                }
            }
        // 长按 2x 快进：按住 0.45s（位移 <24pt）触发，松手恢复。
        let longPress = DragGesture(minimumDistance: 0)
            .onChanged { value in
                isDragging = true
                dragTranslation = value.translation
                scheduleBoostCheck()
            }
            .onEnded { _ in
                isDragging = false
                boostWork?.cancel()
                boostWork = nil
                endBoost()
            }
        // 双指缩放：videoRect 缩放层。
        let magnify = MagnificationGesture()
            .onChanged { value in
                videoScale = min(3.0, max(0.6, baseScale * value))
            }
            .onEnded { value in
                baseScale = min(3.0, max(0.6, baseScale * value))
            }
        return doubleTap
            .simultaneously(with: longPress.simultaneously(with: magnify))
    }

    private func scheduleBoostCheck() {
        guard boostWork == nil else { return }
        let work = DispatchWorkItem {
            guard isDragging,
                  abs(dragTranslation.width) < 24,
                  abs(dragTranslation.height) < 24 else { return }
            beginBoost()
        }
        boostWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func beginBoost() {
        guard rateBeforeBoost == nil else { return }
        rateBeforeBoost = currentRate
        setRate(2.0, announce: false)
        message = "长按 2 倍速快进"
    }

    private func endBoost() {
        guard let restore = rateBeforeBoost else { return }
        rateBeforeBoost = nil
        setRate(restore, announce: false)
    }
    #endif

    // MARK: 播放控制

    private func startPlayback() {
        // G5：外部播放器模式不建 AVPlayer（面板经 ShareLink 交付地址）。
        guard !isExternalPlayer else { return }
        prepare(toPlay: currentEpisode)
    }

    /// 起播 / 切集公共路径：建 playerItem、截图输出、播放记录、续播位置、上报开始。
    private func prepare(toPlay target: EmbyItem) {
        // 直链模式（内容源）优先；否则走服务器 streamingURL。
        let url: URL
        if let directStreamURL {
            url = directStreamURL
        } else if let client = appState.makeClient(),
                  let resolved = client.streamURL(itemID: target.id,
                                                  mode: settings.streamAddressMode) {
            url = resolved
        } else {
            message = "缺少服务器配置"
            return
        }
        currentEpisode = target
        resumeApplied = false
        autoNextTriggered = false
        nextEpisodeHint = nil
        lastReportedSeconds = 0
        trackOptionsLoaded = false
        subtitleMemoryApplied = false
        preferredSubtitleApplied = false

        // 返工 #11：直链带认证头时经 AVURLAsset 选项注入请求头
        //（AVURLAssetHTTPHeaderFieldsKey 双端可用）；否则常规 URL 起播。
        let playerItem: AVPlayerItem
        if let directStreamURL, !directStreamHeaders.isEmpty {
            let asset = AVURLAsset(url: directStreamURL,
                                   options: [AVURLAssetHTTPHeaderFieldsKey: directStreamHeaders])
            playerItem = AVPlayerItem(asset: asset)
        } else {
            playerItem = AVPlayerItem(url: url)
        }
        player.replaceCurrentItem(with: playerItem)
        player.defaultRate = Float(currentRate)
        player.play()
        isPlaying = true

        #if os(iOS)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        playerItem.add(output)
        videoOutput = output
        configureAudioSession()
        #endif

        appState.telemetry.screenView("player")
        // 本地播放记录（App Group，绑定当前服务器）：首页「继续观看」+ 续播记忆数据源。
        let serverID = appState.serverConfig?.id.uuidString
        WatchHistoryStore.shared.record(item: target, serverID: serverID)
        resumePosition = WatchHistoryStore.shared.position(itemID: target.id, serverID: serverID) ?? 0

        Task {
            if let client = appState.makeClient() {
                _ = try? await client.reportPlaybackStart(itemID: target.id)
            }
        }
    }

    /// 播放选集中的某一条。
    private func play(_ target: EmbyItem) {
        prepare(toPlay: target)
        message = target.name
    }

    private func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
    }

    private func seek(by seconds: Double) {
        seek(to: currentSeconds() + seconds)
    }

    private func seek(to seconds: Double) {
        guard seconds >= 0 else { return }
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        lastReportedSeconds = seconds
    }

    /// 跳过片头（N1：时长走设置 introSeconds，默认 30 秒——与原硬编码一致）。
    private func skipIntro() {
        let target = max(0, settings.introSeconds)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        message = "已跳过片头（前 \(Int(target)) 秒）"
        lastReportedSeconds = target
    }

    private func currentSeconds() -> Double {
        let seconds = player.currentItem?.currentTime().seconds ?? 0
        return seconds.isFinite ? max(0, seconds) : 0
    }

    private func currentDuration() -> Double {
        let seconds = player.currentItem?.duration.seconds ?? 0
        return seconds.isFinite ? max(0, seconds) : 0
    }

    private func formattedTime(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    // MARK: 倍速

    private func rateLabel(_ rate: Double) -> String {
        rate == 1.0 ? "正常" : String(format: "×%.2g", rate)
    }

    private func setRate(_ rate: Double, announce: Bool = true) {
        currentRate = rate
        player.defaultRate = Float(rate)
        if announce && rate != 1.0 {
            message = String(format: "倍速播放中 ×%.2g", rate)
        }
    }

    private func cyclePlaybackRate() {
        guard let index = Self.playbackRates.firstIndex(of: currentRate) else {
            setRate(1.0)
            return
        }
        setRate(Self.playbackRates[(index + 1) % Self.playbackRates.count])
    }

    // MARK: 定时关闭

    private func setSleepTimer(_ minutes: Int?) {
        sleepTimerMinutes = minutes
        sleepDeadline = minutes.map { Date().addingTimeInterval(Double($0) * 60) }
        message = minutes.map { "定时关闭：\($0) 分钟后暂停" } ?? "已关闭定时"
    }

    private func cycleSleepTimer() {
        let options: [Int?] = [nil] + Self.sleepOptions.map { Optional($0) }
        let currentIndex = options.firstIndex { $0 == sleepTimerMinutes } ?? 0
        setSleepTimer(options[(currentIndex + 1) % options.count])
    }

    // MARK: 音轨 / 字幕（真切换）

    /// 起播后拉取 mediaSelectionGroup 选项（HLS 下可能为空 → 回退骨架）。
    private func refreshTrackOptions() {
        guard let currentItem = player.currentItem else { return }
        let asset = currentItem.asset
        if let group = asset.mediaSelectionGroup(forMediaCharacteristic: .playsAudible) {
            let options = (group.options ?? []).map { option in
                RealTrackOption(id: option.displayName ?? UUID().uuidString,
                                label: option.displayName ?? "音轨",
                                option: option)
            }
            if !options.isEmpty {
                audioOptions = options
                selectedAudioLabel = currentItem.currentMediaSelection?
                    .selectedOptions(in: group)?.first?.displayName ?? "自动"
            }
        }
        if let group = asset.mediaSelectionGroup(forMediaCharacteristic: .legible) {
            let options = (group.options ?? []).map { option in
                RealTrackOption(id: option.displayName ?? UUID().uuidString,
                                label: option.displayName ?? "字幕",
                                option: option)
            }
            if !options.isEmpty {
                subtitleOptions = options
                selectedSubtitleLabel = currentItem.currentMediaSelection?
                    .selectedOptions(in: group)?.first?.displayName ?? "关闭"
            }
        }
    }

    private func selectAudio(_ option: RealTrackOption) {
        guard let currentItem = player.currentItem,
              let group = currentItem.asset.mediaSelectionGroup(forMediaCharacteristic: .playsAudible) else { return }
        currentItem.currentMediaSelection?.select(option.option, in: group)
        selectedAudioLabel = option.label
    }

    private func selectSubtitle(_ option: RealTrackOption) {
        guard let currentItem = player.currentItem,
              let group = currentItem.asset.mediaSelectionGroup(forMediaCharacteristic: .legible) else { return }
        currentItem.currentMediaSelection?.select(option.option, in: group)
        selectedSubtitleLabel = option.label
        // 字幕记忆（影片/季维度）：App Group 存储，起播后自动恢复。
        if settings.subtitleMemoryEnabled {
            let key = SubtitleMemoryStore.memoryKey(for: currentEpisode)
            var memory = SubtitleMemoryStore.shared.memory(forKey: key) ?? SubtitleMemoryStore.Memory()
            memory.trackID = option.id
            memory.size = settings.subtitleSize
            memory.delay = settings.subtitleDelay
            SubtitleMemoryStore.shared.save(memory, forKey: key)
        }
    }

    /// 字幕记忆恢复（选项加载完成后一次性）。
    private func applySubtitleMemoryIfNeeded() {
        guard settings.subtitleMemoryEnabled,
              !subtitleMemoryApplied,
              !subtitleOptions.isEmpty else { return }
        subtitleMemoryApplied = true
        let key = SubtitleMemoryStore.memoryKey(for: currentEpisode)
        guard let memory = SubtitleMemoryStore.shared.memory(forKey: key),
              let trackID = memory.trackID,
              let option = subtitleOptions.first(where: { $0.id == trackID }) else { return }
        selectSubtitle(option)
    }

    /// N3 首选字幕语言：轨道加载完成后一次性匹配（strings.xml:
    /// default_subtitle_language_tip「选择语言后会在详情页和播放页优先选择匹配字幕」）。
    /// 守卫：设置非空 + 该影片无字幕记忆（记忆轨优先）；失败保持现状不提示。
    private func applyPreferredSubtitleIfNeeded() {
        let language = settings.defaultSubtitleLanguage
        guard !preferredSubtitleApplied, !subtitleOptions.isEmpty else { return }
        preferredSubtitleApplied = true
        guard !language.isEmpty else { return }
        // 记忆轨优先：已有该影片/季的保存轨时不覆盖。
        if settings.subtitleMemoryEnabled {
            let key = SubtitleMemoryStore.memoryKey(for: currentEpisode)
            if SubtitleMemoryStore.shared.memory(forKey: key) != nil { return }
        }
        guard let match = subtitleOptions.first(where: { SubtitleLanguageMatcher.matches($0.label, language: language) }) else { return }
        selectSubtitle(match)
    }

    // MARK: 选集队列

    private var nextEpisode: EmbyItem? {
        guard let index = episodeQueue.firstIndex(where: { $0.id == currentEpisode.id }),
              index + 1 < episodeQueue.count else { return nil }
        return episodeQueue[index + 1]
    }

    private var previousEpisode: EmbyItem? {
        guard let index = episodeQueue.firstIndex(where: { $0.id == currentEpisode.id }),
              index > 0 else { return nil }
        return episodeQueue[index - 1]
    }

    // MARK: 定时心跳（续播 / 片尾 / 定时 / 轨道加载）

    private func controlTick() {
        applyResumeIfNeeded()
        refreshTracksOnce()
        checkSleepTimer()
        checkEpisodeEnd()
    }

    private func refreshTracksOnce() {
        guard !trackOptionsLoaded else { return }
        guard let currentItem = player.currentItem,
              currentItem.status == .readyToPlay else { return }
        trackOptionsLoaded = true
        refreshTrackOptions()
        applySubtitleMemoryIfNeeded()
        // N3：语言偏好仅在轨道加载完成后应用一次（记忆轨优先，见方法内守卫）。
        applyPreferredSubtitleIfNeeded()
    }

    private func applyResumeIfNeeded() {
        guard !resumeApplied else { return }
        let duration = currentDuration()
        guard duration > 0 else { return }
        resumeApplied = true
        guard resumePosition > 1 else { return }
        if resumePosition / duration > 0.95 && settings.promptPlayFromStart {
            showResumePrompt = true
        } else {
            seek(to: resumePosition)
        }
    }

    private func checkSleepTimer() {
        guard let deadline = sleepDeadline, Date() >= deadline else { return }
        sleepDeadline = nil
        sleepTimerMinutes = nil
        player.pause()
        isPlaying = false
        message = "定时关闭：已暂停"
    }

    private func checkEpisodeEnd() {
        let duration = currentDuration()
        guard duration > 30 else { return }
        let remaining = duration - currentSeconds()
        // N1：片尾阈值走设置 outroSeconds（默认 10 秒，下限 5 防 0 值失效）；
        // 自动跳转复用既有 autoNextEpisode 开关 + 片尾提示条（不新写计时器）。
        guard remaining <= max(5, settings.outroSeconds), remaining > 0 else { return }
        guard let next = nextEpisode else { return }
        if settings.autoNextEpisode && !autoNextTriggered {
            autoNextTriggered = true
            play(next)
        } else if nextEpisodeHint == nil {
            nextEpisodeHint = next
        }
    }

    // MARK: 下载

    private func downloadCurrent() {
        // 返工 #4：下载 URL 由 DownloadManager 现拼（Emby 原文件流，
        // 带当前 token 与生效线路），调用方不再传 streamingURL。
        guard DownloadManager.shared.enqueue(itemID: currentEpisode.id,
                                             name: currentEpisode.name) != nil else {
            message = "缺少服务器配置"
            return
        }
        message = "已加入下载队列"
    }

    // MARK: iOS：后台播放 / 画中画 / 截图

    #if os(iOS)
    private func configureAudioSession() {
        guard settings.backgroundPlayback else { return }
        // strings.xml: setting_play_background_tip「开启返回桌面将继续播放」。
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.allowAirPlay])
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    /// 画中画：失败（不支持 / layer 未就绪 / 构造失败）降级为纯后台音频 + 提示。
    private func togglePictureInPicture() {
        if let controller = pipController {
            controller.stopPictureInPicture()
            return
        }
        guard let host = pipHost else {
            message = "画中画不可用，已用后台音频"
            return
        }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            message = "此设备不支持画中画，已用后台音频"
            return
        }
        guard let controller = AVPictureInPictureController(playerLayer: host.playerLayer) else {
            message = "画中画不可用，已用后台音频"
            return
        }
        controller.startPictureInPicture()
        pipController = controller
    }

    /// 截图：AVPlayerItemVideoOutput copyPixelBuffer → 相册（strings.xml: screenshot_saved）。
    private func captureScreenshot() {
        guard let output = videoOutput,
              let currentItem = player.currentItem else {
            message = "截图失败（画面未就绪）"
            return
        }
        let itemTime = currentItem.currentTime()
        guard let pixelBuffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) else {
            message = "截图失败（画面未就绪）"
            return
        }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let context = CIContext()
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else {
            message = "截图失败"
            return
        }
        UIImageWriteToSavedPhotosAlbum(UIImage(cgImage: cgImage), nil, nil, nil)
        message = "截图已保存到相册"
    }
    #endif

    // MARK: 上报（定制点 4 保留）

    /// G16：停止播放时推送 Trakt 历史——仅进度 >80% 才推（避免误推）、
    /// 需 traktSyncEnabled + 已登录；失败静默（详情页有手动推送入口）。
    private func maybePushTraktHistory(seconds: Double) {
        guard settings.traktSyncEnabled,
              !settings.traktAccessToken.isEmpty,
              let runtimeMinutes = currentEpisode.runTimeMinutes, runtimeMinutes > 0,
              seconds / (Double(runtimeMinutes) * 60.0) > 0.8 else { return }
        let trakt = TraktClient(accessToken: settings.traktAccessToken)
        let item = currentEpisode
        Task { _ = try? await trakt.pushHistory(item: item) }
    }

    private func reportProgress(detail: String) {
        guard let client = appState.makeClient() else { return }
        let seconds = currentSeconds()
        guard seconds - lastReportedSeconds >= 10 || detail == "手动上报" else { return }
        lastReportedSeconds = seconds
        let positionTicks = Int(seconds * 10_000_000)
        let serverID = appState.serverConfig?.id.uuidString
        WatchHistoryStore.shared.updatePosition(itemID: currentEpisode.id, serverID: serverID, seconds: seconds)
        Task {
            let ok = await appState.bridge.perform(.playbackProgress,
                                                   itemID: currentEpisode.id,
                                                   itemName: currentEpisode.name) {
                try await client.reportPlaybackProgress(itemID: currentEpisode.id,
                                                        positionTicks: positionTicks,
                                                        runtimeTicks: currentEpisode.runTimeTicks.map { $0 })
                return "上报 \(Int(seconds))s（\(detail)）"
            }
            message = ok ? "进度已上报" : "进度上报失败"
        }
    }

    private func reportStopped() {
        guard let client = appState.makeClient() else { return }
        let seconds = currentSeconds()
        let positionTicks = Int(seconds * 10_000_000)
        let serverID = appState.serverConfig?.id.uuidString
        WatchHistoryStore.shared.updatePosition(itemID: currentEpisode.id, serverID: serverID, seconds: seconds)
        maybePushTraktHistory(seconds: seconds)
        Task {
            _ = await appState.bridge.perform(.playbackStop,
                                              itemID: currentEpisode.id,
                                              itemName: currentEpisode.name) {
                try await client.reportPlaybackStopped(itemID: currentEpisode.id, positionTicks: positionTicks)
                return "停止于 \(Int(seconds))s"
            }
            player.pause()
        }
    }
}

// MARK: - iOS 视频层（AVPlayerLayer 承载）

#if os(iOS)
/// AVPlayerLayer 宿主 UIView：画中画 / 截图需要真实 layer；videoGravity 保持 aspect。
private final class PlayerLayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

private struct EmbyPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    var onViewReady: (PlayerLayerUIView) -> Void

    func makeUIView(context: Context) -> PlayerLayerUIView {
        let view = PlayerLayerUIView()
        view.playerLayer.videoGravity = .resizeAspect
        onViewReady(view)
        return view
    }

    func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
}
#endif
