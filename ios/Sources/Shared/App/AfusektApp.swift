import SwiftUI

/// AfusektSwift 入口：Android 版 AfuseKt（Emby/Jellyfin/网盘媒体播放器）的 iOS/tvOS 复刻 + 定制版。
///
/// 定制点索引：
/// 1. 永久 PRO 解锁 —— Core/Entitlements.swift、Core/FeatureFlags.swift、Services/PurchaseService.swift
/// 2. 移除遥测与更新 —— Services/Telemetry.swift（NullTelemetry 全部落空，无更新检查 UI）
/// 3. 绕过 TV 登录 —— Network/OfficialAccountService.swift（tvOS 用 NoLoginAccountService）+ App/RootView.swift
/// 4. 局域网写入桥接 —— Services/WriteBridge.swift、Network/EmbyClient.swift（写操作）、UI/WriteLogView.swift
@main
struct AfusektApp: App {
    @StateObject private var appState = AppState()

    #if os(iOS)
    /// B+C 返工 #6：后台会话系统回调（iOS/AppDelegate.swift）。
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appState)
                // G17 开屏动画：主题色 logo 渐显 + 淡出（0.9s 自动消失）。
                .overlay {
                    SplashScreenOverlay()
                }
        }
    }
}
