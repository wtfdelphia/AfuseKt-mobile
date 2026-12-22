import SwiftUI

// MARK: - 开屏动画（batch3 G17）

/// 开屏覆盖层：主题色底 + 应用图形渐显放大 + 淡出过渡（保守实现——
/// 无额外资源依赖；RootView/AfusektApp 挂 overlay，0.9s 后自动淡出）。
/// 双端可用（纯 SwiftUI）；不拦截事件（allowsHitTesting false）。
struct SplashScreenOverlay: View {
    @ObservedObject private var theme = ThemeStore.shared
    @State private var logoVisible = false
    @State private var isPresented = true

    var body: some View {
        ZStack {
            theme.accent
                .opacity(0.96)
            VStack(spacing: 14) {
                Image(systemName: "play.rectangle.fill")
                    .font(.system(size: 72))
                    .foregroundStyle(.white)
                    .scaleEffect(logoVisible ? 1.0 : 0.6)
                    .opacity(logoVisible ? 1 : 0)
                Text("Afusekt")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .opacity(logoVisible ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .opacity(isPresented ? 1 : 0)
        .animation(.easeOut(duration: 0.45), value: isPresented)
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: logoVisible)
        .task {
            logoVisible = true
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            isPresented = false
        }
    }
}
