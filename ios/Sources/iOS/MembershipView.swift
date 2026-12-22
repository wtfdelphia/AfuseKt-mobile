import SwiftUI

/// 会员权益页（Phase B §6）：
/// - 权益列表（永久会员权益 + Pro 额外权益，对应 strings.xml vip_features /
///   vip_forever_pro_user_desc）与当前解锁状态展示；
/// - 卡密兑换：`AFUSE-XXXX-XXXX` 格式本地校验 + App Group 已兑换集合去重，
///   成功提示「兑换成功,下次打开APP生效」（secret_exchange 语义）；
/// - 恢复购买按钮（PurchaseService，本地解锁实现）。
struct MembershipView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @ObservedObject private var entitlements: EntitlementStore

    @State private var secretCode = ""
    @State private var secretError: String?
    @State private var secretMessage: String?
    @State private var pendingSecret: String?
    @State private var isRestoring = false
    @State private var restoreMessage: String?

    private let secretDefaults: UserDefaults

    /// 永久会员权益（FeatureFlags 门控，全部对应 Android 版 isPro）。
    private let membershipRows: [(name: String, detail: String)] = [
        ("聚合搜索", "跨服务聚合关键词搜索"),
        ("播放器高级设置", "倍速 / 字幕 / 弹幕 / 定时关闭等完整设置"),
        ("片头片尾跳过", "PRO 片头片尾时间点一键跳过"),
        ("多服务版本", "同一影片的多服务版本切换"),
    ]

    /// Pro 额外权益（strings.xml: vip_forever_pro_user_desc）。
    private let proRows: [(name: String, detail: String)] = [
        ("资源库云端上传 / 拉取与自动同步", "多端线路同步需要 Pro 会员；云服务托管于原厂服务器（attemptd.work），服务不可用时优雅降级。"),
        ("TV 端使用权", "同一账号在 tvOS 端继续使用全部功能"),
        // batch4 G16 兑现（strings.xml: vip_feature_sync_trakt）。
        ("Trakt 同步", "Trakt 同步：同步观看历史与播放进度（第三方公共服务，使用自有 Trakt 账号）。"),
    ]

    init() {
        _entitlements = ObservedObject(wrappedValue: EntitlementStore.shared)
        self.secretDefaults = UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
    }

    private var redeemedCodes: [String] {
        (secretDefaults.stringArray(forKey: "afusekt.secret.codes") as [String]?) ?? []
    }

    var body: some View {
        List {
            statusSection
            membershipSection
            proBenefitSection
            secretSection
            restoreSection
        }
        .navigationTitle("会员")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }
            }
        }
        .confirmationDialog("你的密钥有效，是否兑换？一旦进行兑换后，无法进行退款。",
                            isPresented: Binding(
                                get: { pendingSecret != nil },
                                set: { if !$0 { pendingSecret = nil } })) {
            Button("兑换", role: .destructive) {
                if let code = pendingSecret {
                    redeem(code: code)
                }
                pendingSecret = nil
            }
            Button("取消", role: .cancel) { pendingSecret = nil }
        }
    }

    // MARK: 当前状态

    private var statusSection: some View {
        Section("当前状态") {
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
            }
        }
    }

    // MARK: 权益列表

    private var membershipSection: some View {
        Section {
            ForEach(membershipRows, id: \.name) { row in
                benefitRow(name: row.name, detail: row.detail, locked: !entitlements.isPro)
            }
        } header: {
            Text("会员功能权益")
        }
    }

    private var proBenefitSection: some View {
        Section {
            ForEach(proRows, id: \.name) { row in
                benefitRow(name: row.name, detail: row.detail, locked: !entitlements.isPro)
            }
        } header: {
            Text("Pro 额外权益")
        } footer: {
            Text("包含永久会员全部权益，额外解锁资源库云端上传、拉取与自动同步，以及 TV 端使用权。")
        }
    }

    private func benefitRow(name: String, detail: String, locked: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: locked ? "lock" : "checkmark.seal.fill")
                .foregroundStyle(locked ? AnyShapeStyle(.secondary) : AnyShapeStyle(.green))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: 卡密兑换

    private var secretSection: some View {
        Section {
            TextField("填写兑换码", text: $secretCode)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .font(.body.monospaced())
            Button("兑换") {
                submitSecret()
            }
            .disabled(secretCode.trimmingCharacters(in: .whitespaces).isEmpty)
            if let secretError {
                Text(secretError).font(.footnote).foregroundStyle(.red)
            }
            if let secretMessage {
                Text(secretMessage).font(.footnote).foregroundStyle(.green)
            }
        } header: {
            Text("兑换卡密")
        } footer: {
            Text("格式：AFUSE-XXXX-XXXX（4 位字母或数字）。兑换后下次打开 APP 生效。")
        }
    }

    // MARK: 恢复购买

    private var restoreSection: some View {
        Section {
            Button {
                restore()
            } label: {
                HStack {
                    if isRestoring { ProgressView() }
                    Text("恢复购买")
                }
            }
            .disabled(isRestoring)
            if let restoreMessage {
                Text(restoreMessage).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("恢复购买")
        } footer: {
            Text("恢复购买请使用购买时的账号；本定制版为本地解锁，恢复即置为永久 PRO。")
        }
    }

    // MARK: 动作

    private func submitSecret() {
        let code = secretCode.trimmingCharacters(in: .whitespaces).uppercased()
        secretError = nil
        secretMessage = nil
        guard Self.isValidSecret(code) else {
            secretError = "兑换码格式不正确（应为 AFUSE-XXXX-XXXX）"
            return
        }
        if redeemedCodes.contains(code) {
            secretError = "该兑换码已兑换过"
            return
        }
        pendingSecret = code
    }

    private func redeem(code: String) {
        secretDefaults.set(redeemedCodes + [code], forKey: "afusekt.secret.codes")
        secretCode = ""
        secretMessage = "兑换成功，下次打开 APP 生效"
        entitlements.setPermanentPro(true)
    }

    private func restore() {
        isRestoring = true
        Task {
            defer { isRestoring = false }
            do {
                try await appState.purchaseService.restorePurchases()
                restoreMessage = "Google Play 会员购买已恢复（本地解锁）"
            } catch {
                restoreMessage = error.localizedDescription
            }
        }
    }

    /// 卡密格式：AFUSE-XXXX-XXXX（XXXX 为 4 位字母或数字）。
    static func isValidSecret(_ code: String) -> Bool {
        let pattern = "^AFUSE-[A-Z0-9]{4}-[A-Z0-9]{4}$"
        return code.range(of: pattern, options: .regularExpression) != nil
    }
}
