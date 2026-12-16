import SwiftUI

/// 根视图：
/// - iOS：未配置 Emby 服务器时先进 ServerSetupView（多服务器），配置后进入 RootTabView。
/// - tvOS：定制点 3 —— 不要求官方账号登录，TVHomeView 直接进入媒体库首页，
///   Emby 配置来自 App Group 共享（由 iOS 端写入）。
struct RootView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        #if os(tvOS)
        TVHomeView()
        #else
        Group {
            if appState.isServerConfigured {
                RootTabView()
            } else {
                ServerSetupView()
            }
        }
        #endif
    }
}
