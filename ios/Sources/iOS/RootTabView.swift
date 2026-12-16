import SwiftUI

/// iOS 导航壳（Phase A §3-1 + Phase B §5）：首页 / 资源库 / 搜索 / 下载 / 设置。
/// - tvOS 不走本视图（RootView 直接进 TVHomeView，行为不变）；
/// - 主题色（ThemeStore，App Group 共享）作为整壳 tint。
struct RootTabView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var theme = ThemeStore.shared

    @State private var showingSetup = false

    var body: some View {
        // 三轮返工 #2 的 401 落点：RootTabView 是 iOS-only 目录、
        // 零平台守卫，且 401 均来自 tab 内页面经 makeClient 的请求——
        // 顶部提示条 + sheet 进 ServerSetupView 重新登录，编译最稳。
        VStack(spacing: 0) {
            if appState.needsRelogin {
                Button {
                    appState.needsRelogin = false
                    showingSetup = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("凭据失效，请重新登录")
                            .font(.footnote)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .background(theme.accent.opacity(0.12))
                }
                .buttonStyle(.plain)
            }
            tabContent
        }
        .tint(theme.accent)
        .sheet(isPresented: $showingSetup) {
            ServerSetupView()
        }
    }

    private var tabContent: some View {
        TabView {
            HomeView()
                .tabItem {
                    Label("首页", systemImage: "house.fill")
                }
            LibraryView()
                .tabItem {
                    Label("资源库", systemImage: "film.stack")
                }
            SearchView()
                .tabItem {
                    Label("搜索", systemImage: "magnifyingglass")
                }
            DownloadView()
                .tabItem {
                    Label("下载", systemImage: "arrow.down.circle")
                }
            SettingsView()
                .tabItem {
                    Label("设置", systemImage: "gearshape.fill")
                }
        }
        .tint(theme.accent)
    }
}
