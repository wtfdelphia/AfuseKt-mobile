import SwiftUI

/// iOS 导航壳（Phase A §3-1）：首页 / 资源库 / 搜索 / 设置。
/// - 下载 tab 留待 Phase B（GAP §1-D），此处先不做占位；
/// - tvOS 不走本视图（RootView 直接进 TVHomeView，行为不变）；
/// - 主题色（ThemeStore，App Group 共享）作为整壳 tint。
struct RootTabView: View {
    @ObservedObject private var theme = ThemeStore.shared

    var body: some View {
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
            SettingsView()
                .tabItem {
                    Label("设置", systemImage: "gearshape.fill")
                }
        }
        .tint(theme.accent)
    }
}
