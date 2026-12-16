import SwiftUI

/// 设置页：
/// - 定制点 1：展示「永久 PRO 已解锁」状态 + PRO 功能开关列表 + 本地商品（无 StoreKit）。
/// - 定制点 2：无任何更新检查入口（Android 版是手动打开 GitHub releases 页）。
struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var appSettings = AppSettings.shared
    @ObservedObject private var theme = ThemeStore.shared

    @State private var isRestoring = false
    @State private var restoreMessage: String?

    private var entitlements: EntitlementStore { appState.entitlements }
    private var flags: FeatureFlags { appState.featureFlags }

    var body: some View {
        NavigationView {
            Form {
                entitlementSection
                featureSection
                playerSection
                serverSection
                themeSection
                aboutSection
            }
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private var entitlementSection: some View {
        Section {
            HStack {
                Image(systemName: entitlements.isPro ? "crown.fill" : "crown")
                    .foregroundStyle(.yellow)
                VStack(alignment: .leading) {
                    Text(entitlements.isPro ? "永久 PRO 已解锁" : "免费版本")
                        .font(.headline)
                    Text("tier = \(entitlements.tier) · roles = \(entitlements.officialRoles.joined(separator: ","))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if entitlements.isPro {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            ForEach(appState.purchaseService.products) { product in
                HStack {
                    Text(product.title)
                    Spacer()
                    Text(product.priceDisplay)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Button {
                restore()
            } label: {
                HStack {
                    if isRestoring { ProgressView() }
                    Text("恢复购买（本地解锁）")
                }
            }
            .disabled(isRestoring)
            if let restoreMessage {
                Text(restoreMessage).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("会员（对应 Android 版 Google tier）")
        }
    }

    private var featureSection: some View {
        Section {
            ForEach(flags.proFeatureRows, id: \.name) { row in
                HStack {
                    Text(row.name)
                    Spacer()
                    Image(systemName: row.enabled ? "checkmark.seal.fill" : "lock")
                        .foregroundStyle(row.enabled ? .green : .secondary)
                }
            }
        } header: {
            Text("PRO 功能（FeatureFlags，全部放行）")
        } footer: {
            Text("以上门控在 Android 版均为 isPro；本定制版默认永久 PRO，直接放行。")
        }
    }

    private var playerSection: some View {
        Section("播放器") {
            Toggle("片头片尾跳过", isOn: $appSettings.skipIntroEnabled)
            Toggle("服务器发现优先走局域网 mDNS", isOn: $appSettings.preferLANDiscovery)
        }
    }

    private var serverSection: some View {
        Section("Emby 服务器") {
            if let config = appState.serverConfig {
                LabeledContent("名称", value: config.name)
                LabeledContent("地址", value: "\(config.baseURL.hostString):\(config.port)")
                LabeledContent("用户", value: config.userName.isEmpty ? config.username : config.userName)
            } else {
                Text("未配置").foregroundStyle(.secondary)
            }
            NavigationLink {
                WriteLogView()
            } label: {
                Label("写入记录", systemImage: "square.and.pencil")
            }
        }
    }

    private var aboutSection: some View {
        Section("关于") {
            LabeledContent("版本", value: "1.0.0")
            Text("定制版：永久 PRO · 无遥测/更新 · TV 免登录 · 局域网写入桥。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// 主题色（Phase A §3-6 外观基座）：App Group 存储，双端共享。
    private var themeSection: some View {
        Section {
            ForEach(ThemeColorOption.allCases) { option in
                Button {
                    theme.colorOption = option
                } label: {
                    HStack {
                        Circle()
                            .fill(option.color)
                            .frame(width: 22, height: 22)
                        Text(option.displayName)
                            .foregroundStyle(.primary)
                        Spacer()
                        if theme.colorOption == option {
                            Image(systemName: "checkmark")
                                .foregroundStyle(theme.accent)
                        }
                    }
                }
            }
        } header: {
            Text("主题色")
        } footer: {
            Text("可选主题色：选择一个您喜欢的主题色，立即生效（深色优先配色跟随系统）。")
        }
    }

    private func restore() {
        isRestoring = true
        Task {
            defer { isRestoring = false }
            do {
                try await appState.purchaseService.restorePurchases()
                restoreMessage = "已解锁全部购买内容（LocalUnlockPurchaseService）"
            } catch {
                restoreMessage = error.localizedDescription
            }
        }
    }
}

private extension URL {
    var hostString: String { host ?? "-" }
}
