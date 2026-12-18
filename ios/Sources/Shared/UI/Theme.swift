import SwiftUI

// MARK: - 外观基座（Phase A §3-6）：主题色 / 毛玻璃容器 / 通用组件

/// 可选主题色（3–5 色色板，存 App Group，iOS/tvOS 两端共享）。
/// 对应 Android 版「主题 / 可选主题色」（strings.xml: theme / optional_theme_colors）。
enum ThemeColorOption: String, CaseIterable, Identifiable, Codable {
    case blue
    case purple
    case pink
    case orange
    case green

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .blue: return "蓝色"
        case .purple: return "紫色"
        case .pink: return "玫粉"
        case .orange: return "琥珀"
        case .green: return "翠绿"
        }
    }

    var color: Color {
        switch self {
        case .blue: return Color(red: 0.23, green: 0.51, blue: 0.96)
        case .purple: return Color(red: 0.55, green: 0.36, blue: 0.97)
        case .pink: return Color(red: 0.93, green: 0.33, blue: 0.61)
        case .orange: return Color(red: 0.96, green: 0.55, blue: 0.15)
        case .green: return Color(red: 0.20, green: 0.70, blue: 0.45)
        }
    }
}

/// 主题存储（App Group 持久化；深色优先配色由系统深色模式承载，这里只管主题色）。
@MainActor
final class ThemeStore: ObservableObject {
    static let shared = ThemeStore()

    private let defaults: UserDefaults
    private enum Keys {
        static let color = "afusekt.theme.color"
    }

    @Published var colorOption: ThemeColorOption {
        didSet { defaults.set(colorOption.rawValue, forKey: Keys.color) }
    }

    init(defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        if let raw = store.string(forKey: Keys.color),
           let option = ThemeColorOption(rawValue: raw) {
            self.colorOption = option
        } else {
            self.colorOption = .blue
        }
    }

    /// 当前主题强调色（Tint / 选中态 / 高亮）。
    var accent: Color { colorOption.color }
}

// MARK: - 毛玻璃容器

/// 毛玻璃容器（.ultraThinMaterial 封装）：首页轮播卡片 / 详情弹层等通用背景。
/// 设置「玻璃 UI」关闭时降级为半透明纯色（Phase B §3 外观）。
struct GlassContainer<Content: View>: View {
    var cornerRadius: CGFloat = 16
    @ViewBuilder private let content: () -> Content

    init(cornerRadius: CGFloat = 16, @ViewBuilder content: @escaping () -> Content) {
        self.cornerRadius = cornerRadius
        self.content = content
    }

    var body: some View {
        content()
            .padding(12)
            .background {
                if AppSettings.shared.glassUIEnabled {
                    RoundedRectangle(cornerRadius: cornerRadius).fill(.ultraThinMaterial)
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(Color.black.opacity(0.35))
                }
            }
    }
}

// MARK: - 通用组件

/// 栏目标题（首页横向 row / 资源库分节共用）。
struct SectionHeader: View {
    let title: String

    var body: some View {
        HStack {
            Text(title)
                .font(.title3.bold())
            Spacer()
        }
        .padding(.horizontal, 2)
    }
}

/// 空状态 / 错误重试组件。
struct EmptyStateView: View {
    var title: String
    var message: String? = nil
    var systemImage: String = "tray"
    var retryTitle: String? = nil
    var onRetry: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if let retryTitle, let onRetry {
                Button(retryTitle, action: onRetry)
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .padding(.horizontal)
    }
}
