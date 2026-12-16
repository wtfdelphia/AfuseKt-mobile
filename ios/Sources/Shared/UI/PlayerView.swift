import SwiftUI
import AVKit

/// 播放器（AVPlayerVideoPlayer 占位 + 音轨/字幕选择菜单骨架 + 进度上报）。
///
/// - 播放内核：AVKit VideoPlayer 承载 AVPlayer（对齐 Android 版 ExoPlayer 位置）。
/// - 音轨/字幕菜单骨架：真实条目解析接入点留在 audioTracks/subtitleTracks。
/// - 片头跳过（PRO，定制点 1）：introSkip 时提供「跳过片头」按钮。
/// - 进度上报（定制点 4）：每 15 秒 + 退出时经 WriteBridge 写 /emby/Sessions/Playing/Progress。
struct PlayerView: View {
    let item: EmbyItem

    @EnvironmentObject private var appState: AppState

    @State private var player = AVPlayer()
    @State private var audioTracks: [MediaTrack] = [
        MediaTrack(id: "auto", label: "自动"),
        MediaTrack(id: "zh", label: "国语"),
        MediaTrack(id: "en", label: "英语"),
    ]
    @State private var subtitleTracks: [MediaTrack] = [
        MediaTrack(id: "off", label: "关闭"),
        MediaTrack(id: "zh", label: "简体中文"),
        MediaTrack(id: "en", label: "English"),
    ]
    @State private var selectedAudioTrackID = "auto"
    @State private var selectedSubtitleTrackID = "off"
    @State private var lastReportedSeconds: Double = 0
    @State private var message: String?

    private let reportTicker = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    struct MediaTrack: Identifiable, Hashable {
        var id: String
        var label: String
    }

    private var flags: FeatureFlags { appState.featureFlags }

    var body: some View {
        VideoPlayer(player: player)
            .ignoresSafeArea()
            .overlay(alignment: .topTrailing) {
                trackMenu
                    .padding(.trailing, 16)
                    .padding(.top, 8)
            }
            .overlay(alignment: .bottom) {
                if let message {
                    Text(message)
                        .font(.footnote)
                        .padding(8)
                        .background(.thinMaterial, in: Capsule())
                        .padding(.bottom, 12)
                }
            }
            .navigationTitle(item.name)
            .onAppear { startPlayback() }
            .onDisappear { reportStopped() }
            .onReceive(reportTicker) { _ in reportProgress(detail: "定时上报") }
    }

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
            Section("音轨") {
                ForEach(audioTracks) { track in
                    Button {
                        selectedAudioTrackID = track.id
                        // 接入点：AVPlayer video / text group 切换。
                    } label: {
                        if track.id == selectedAudioTrackID {
                            Label(track.label, systemImage: "checkmark")
                        } else {
                            Text(track.label)
                        }
                    }
                }
            }
            Section("字幕") {
                ForEach(subtitleTracks) { track in
                    Button {
                        selectedSubtitleTrackID = track.id
                    } label: {
                        if track.id == selectedSubtitleTrackID {
                            Label(track.label, systemImage: "checkmark")
                        } else {
                            Text(track.label)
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
        } label: {
            Image(systemName: "ellipsis.circle.fill")
                .font(.title2)
                .padding(8)
                .background(.thinMaterial, in: Circle())
        }
    }

    /// tvOS 16 降级：按钮直接循环切换当前音轨/字幕。
    private var legacyTrackMenu: some View {
        VStack(alignment: .trailing, spacing: 8) {
            Button {
                cycle(audioTracks, selected: $selectedAudioTrackID)
            } label: {
                Label(trackLabel(audioTracks, selectedAudioTrackID), systemImage: "waveform")
            }
            Button {
                cycle(subtitleTracks, selected: $selectedSubtitleTrackID)
            } label: {
                Label(trackLabel(subtitleTracks, selectedSubtitleTrackID), systemImage: "captions.bubble")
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
        }
        .font(.footnote)
        .labelStyle(.titleOnly)
        .padding(10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private func trackLabel(_ tracks: [MediaTrack], _ selectedID: String) -> String {
        tracks.first(where: { $0.id == selectedID })?.label ?? "自动"
    }

    private func cycle(_ tracks: [MediaTrack], selected: Binding<String>) {
        guard !tracks.isEmpty else { return }
        let current = tracks.firstIndex(where: { $0.id == selected.wrappedValue }) ?? -1
        selected.wrappedValue = tracks[(current + 1) % tracks.count].id
    }

    // MARK: 播放控制

    private func startPlayback() {
        guard let client = appState.makeClient(),
              let url = client.streamingURL(itemID: item.id) else {
            message = "缺少服务器配置"
            return
        }
        let playerItem = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: playerItem)
        player.play()
        appState.telemetry.screenView("player")
        // 本地播放记录（App Group，绑定当前服务器）：首页「继续观看」的数据源之一。
        WatchHistoryStore.shared.record(item: item,
                                        serverID: appState.serverConfig?.id.uuidString)
        Task {
            if let client = appState.makeClient() {
                _ = try? await client.reportPlaybackStart(itemID: item.id)
            }
        }
    }

    private func skipIntro() {
        player.seek(to: CMTime(seconds: 30, preferredTimescale: 600))
        message = "已跳过片头（前 30 秒）"
        lastReportedSeconds = 30
    }

    private func currentSeconds() -> Double {
        let seconds = player.currentItem?.currentTime().seconds ?? 0
        return seconds.isFinite ? max(0, seconds) : 0
    }

    private func reportProgress(detail: String) {
        guard let client = appState.makeClient() else { return }
        let seconds = currentSeconds()
        guard seconds - lastReportedSeconds >= 10 || detail == "手动上报" else { return }
        lastReportedSeconds = seconds
        let positionTicks = Int(seconds * 10_000_000)
        Task {
            let ok = await appState.bridge.perform(.playbackProgress,
                                                   itemID: item.id,
                                                   itemName: item.name) {
                try await client.reportPlaybackProgress(itemID: item.id,
                                                        positionTicks: positionTicks,
                                                        runtimeTicks: item.runTimeTicks.map { $0 })
                return "上报 \(Int(seconds))s（\(detail)）"
            }
            message = ok ? "进度已上报" : "进度上报失败"
        }
    }

    private func reportStopped() {
        guard let client = appState.makeClient() else { return }
        let seconds = currentSeconds()
        let positionTicks = Int(seconds * 10_000_000)
        Task {
            _ = await appState.bridge.perform(.playbackStop,
                                              itemID: item.id,
                                              itemName: item.name) {
                try await client.reportPlaybackStopped(itemID: item.id, positionTicks: positionTicks)
                return "停止于 \(Int(seconds))s"
            }
            player.pause()
        }
    }
}
