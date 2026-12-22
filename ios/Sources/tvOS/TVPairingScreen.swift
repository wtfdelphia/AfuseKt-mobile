import SwiftUI

// MARK: - 4c-0T 配对握手 tvOS 侧 UI（指纹确认弹层 + 已配对手机管理）

/// 指纹确认弹层（🔴 4）：「「XX 的 iPhone」请求配对，指纹 XXXX」——手机
/// 设置页显示同一指纹（SHA256(tvPub‖phonePub) 前 8 位）。主动中间人能拿
/// 手机发来的证明离线穷举 10⁶ 个码伪造证明，只有这一步双端数字比对能挡住
/// （无 PAKE 前提下最稳）：遥控器按「允许」才存钥。
struct TVPairingConfirmOverlay: View {
    @ObservedObject private var receiver = SendToTVReceiver.shared

    var body: some View {
        if let pending = receiver.pendingPairing {
            ZStack {
                Color.black.opacity(0.6)
                    .ignoresSafeArea()
                VStack(spacing: 20) {
                    Text("「\(pending.phoneName)的 iPhone」请求配对")
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    VStack(spacing: 6) {
                        Text("指纹")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(formatFingerprint(pending.fingerprint))
                            .font(.system(.title, design: .monospaced).bold())
                    }
                    Text("与手机屏幕上显示的指纹核对一致后按「允许」。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 24) {
                        Button {
                            receiver.confirmPendingPairing(allowed: true)
                        } label: {
                            Text("允许")
                                .padding(.horizontal, 24)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        Button {
                            receiver.confirmPendingPairing(allowed: false)
                        } label: {
                            Text("拒绝")
                                .padding(.horizontal, 24)
                                .padding(.vertical, 8)
                        }
                    }
                }
                .padding(40)
                .background(RoundedRectangle(cornerRadius: 8).fill(.thinMaterial))
                .padding(48)
            }
        }
    }

    /// 指纹分组展示（8 位 hex → 4+4，遥控器可读性）。
    private func formatFingerprint(_ fingerprint: String) -> String {
        guard fingerprint.count == 8 else { return fingerprint.uppercased() }
        let first = fingerprint.index(fingerprint.startIndex, offsetBy: 4)
        return "\(fingerprint[..<first]) \(fingerprint[first...])"
    }
}

/// 已配对手机列表（🟡 4c-0T）：TV 端展示 + 解除配对入口——phone 密钥不再
/// 只增不减。入口在 TV 首页 headerRow「已配对手机」。
struct TVPairedPhonesScreen: View {
    @ObservedObject private var pairing = PairingStore.shared

    var body: some View {
        List {
            if pairing.pairedPhones.isEmpty {
                Text("暂无已配对手机——回到首页按「配对新手机」，2 分钟内输入配对码。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(pairing.pairedPhones) { phone in
                HStack(spacing: 16) {
                    Label(phone.name.isEmpty ? "iPhone" : phone.name,
                          systemImage: "iphone")
                    Text(String(phone.id.prefix(8)))
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        pairing.removePairedPhone(phone.id)
                    } label: {
                        Text("解除配对")
                    }
                }
            }
        }
        .navigationTitle("已配对手机")
    }
}
