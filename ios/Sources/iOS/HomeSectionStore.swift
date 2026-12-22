import Foundation

// MARK: - iOS 首页栏目配置（4c-1 T2）

/// iOS 首页栏目配置：key ↔ 显隐 + 顺序。App Group 持久化（对齐 TVSectionStore
/// 的 TV 侧语义，见 SendToTVService.swift）。strings.xml: home_view_pj_set_title
/// 「首页栏目配置」/ home_view_pj_set_title_tip「配置首页栏目的展示与隐藏」/
/// tmdb_order_tip「长按拖动项目以调整顺序，点击开关控制显示/隐藏」。
///
/// 管的是 iOS 首页下方可配置栏目（继续观看 / 最近添加 / 自定义栏目 / 内容源 /
/// Trakt 日历）；orderedKeys 在列 = 可见，顺序 = 展示顺序。顶部轮播 / 媒体库
/// 分面 / 本地库由 homeMode 决定，不参与配置。
final class HomeSectionStore: ObservableObject {
    static let shared = HomeSectionStore()

    /// 栏目注册项（顺序 = 默认展示顺序）。
    struct Section: Identifiable {
        var key: String
        var title: String
        var systemImage: String
        var id: String { key }
    }

    /// 可配置栏目（iOS 首页下方分节；顺序 = 默认顺序）。
    static let registry: [Section] = [
        Section(key: "continueWatching", title: "继续观看", systemImage: "play.circle"),
        Section(key: "recentlyAdded", title: "最近添加", systemImage: "clock"),
        Section(key: "customSections", title: "自定义栏目", systemImage: "rectangle.stack"),
        Section(key: "contentSource", title: "内容源", systemImage: "externaldrive.connected.to.line.below"),
        Section(key: "traktCalendar", title: "Trakt 追剧日历", systemImage: "calendar"),
    ]

    private let defaults: UserDefaults
    private static let storageKey = "afusekt.home.sections"

    /// 可见栏目 key（有序；在列 = 可见，顺序 = 展示顺序）。
    @Published private(set) var orderedKeys: [String]

    init(defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        if let data = store.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            // 过滤非法 key（registry 演进后旧数据可能含已删项）。
            let allowed = Set(Self.registry.map { $0.key })
            self.orderedKeys = decoded.filter { allowed.contains($0) }
        } else {
            self.orderedKeys = Self.registry.map { $0.key }
        }
    }

    func isVisible(_ key: String) -> Bool { orderedKeys.contains(key) }

    /// 隐藏 = 移出列表；显示 = 追加到末尾。
    func setVisible(_ key: String, _ visible: Bool) {
        var keys = orderedKeys
        if visible {
            if !keys.contains(key) { keys.append(key) }
        } else {
            keys.removeAll { $0 == key }
        }
        orderedKeys = keys
        persist()
    }

    /// 拖拽排序（配置页 onMove 用；对齐 CustomSectionsEditorView.onMove）。
    func move(from source: IndexSet, to destination: Int) {
        orderedKeys.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    /// 按当前顺序 + 可见性返回注册项（首页渲染与配置页共用）。
    var orderedVisibleSections: [Section] {
        orderedKeys.compactMap { key in Self.registry.first { $0.key == key } }
    }

    /// 被隐藏的注册项（配置页「已隐藏」分组）。
    var hiddenSections: [Section] {
        Self.registry.filter { !orderedKeys.contains($0.key) }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(orderedKeys) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}