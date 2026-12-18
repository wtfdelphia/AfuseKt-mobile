import SwiftUI

/// tab 注册项（G9 导航配置的数据模型；持久化只存 key）。
struct RootTabItem: Identifiable {
    let key: String
    let title: String
    let systemImage: String
    /// 恒显 tab（首页 + 设置——验收「隐藏其余后设置入口仍可进」）。
    let pinned: Bool

    var id: String { key }
}

/// iOS 导航壳（Phase A §3-1 + Phase B §5 + batch2 G9）：
/// 首页 / 资源库 / 搜索 / 下载 / 设置，按 AppSettings 导航配置显隐与排序
/// （注册表顺序即展示顺序；首页与设置恒显）。
/// - tvOS 不走本视图（RootView 直接进 TVHomeView，行为不变）；
/// - 主题色（ThemeStore，App Group 共享）作为整壳 tint；
/// - 首屏落点跟随「启动首页」设置（launchTab；隐藏/非法时回退首页）。
struct RootTabView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var theme = ThemeStore.shared
    @ObservedObject private var settings = AppSettings.shared

    @State private var showingSetup = false
    @State private var selection: String

    /// tab 注册表（顺序 = 底栏顺序；SettingsView 的导航分节共用）。
    static let tabRegistry: [RootTabItem] = [
        RootTabItem(key: "home", title: "首页", systemImage: "house.fill", pinned: true),
        RootTabItem(key: "library", title: "资源库", systemImage: "film.stack", pinned: false),
        RootTabItem(key: "search", title: "搜索", systemImage: "magnifyingglass", pinned: false),
        RootTabItem(key: "download", title: "下载", systemImage: "arrow.down.circle", pinned: false),
        RootTabItem(key: "settings", title: "设置", systemImage: "gearshape.fill", pinned: true),
    ]

    init() {
        _selection = State(initialValue: Self.resolveSelection(launchTab: AppSettings.shared.launchTab,
                                                               hiddenTabs: AppSettings.shared.hiddenTabs))
    }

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
        // G9：设置页改导航配置后即时校正（启动 tab 被隐藏 / 隐藏集变化）。
        .onChange(of: settings.hiddenTabs) { _ in
            if !visibleTabs.contains(where: { $0.key == selection }) {
                selection = Self.resolveSelection(launchTab: settings.launchTab,
                                                  hiddenTabs: settings.hiddenTabs)
            }
        }
    }

    /// 可见 tab（注册表顺序过滤隐藏项）。
    private var visibleTabs: [RootTabItem] {
        RootTabView.tabRegistry.filter { $0.pinned || !settings.hiddenTabs.contains($0.key) }
    }

    private var tabContent: some View {
        TabView(selection: $selection) {
            ForEach(visibleTabs) { tab in
                tabContent(for: tab.key)
                    .tabItem {
                        Label(tab.title, systemImage: tab.systemImage)
                    }
                    .tag(tab.key)
            }
        }
        .tint(theme.accent)
    }

    @ViewBuilder
    private func tabContent(for key: String) -> some View {
        switch key {
        case "library":
            LibraryView()
        case "search":
            SearchView()
        case "download":
            DownloadView()
        case "settings":
            SettingsView()
        default:
            HomeView()
        }
    }

    /// 首屏落点解析：launchTab 可见时用之，否则回退第一个可见 tab（首页恒显）。
    private static func resolveSelection(launchTab: String, hiddenTabs: [String]) -> String {
        let registry = RootTabView.tabRegistry
        let visible = registry.filter { $0.pinned || !hiddenTabs.contains($0.key) }
        if visible.contains(where: { $0.key == launchTab }) {
            return launchTab
        }
        return visible.first?.key ?? "home"
    }
}
