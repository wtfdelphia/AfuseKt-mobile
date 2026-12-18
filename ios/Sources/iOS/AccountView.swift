import SwiftUI

/// 官方账号页（batch1 G1，对应 Android 版账号中心；服务 = attemptd.work）：
/// - 登录表单（邮箱/密码；服务器要求时出「二步验证码」输入，strings.xml: otp_code）；
/// - 注册（同表单 + 注册按钮；服务器无端点时按钮保留、错误提示）；
/// - 状态卡：已登录 = 显示名 + 邮箱 + Token 有效（token 失效语义见
///   strings.xml: token_error「Token失效，请重新登录」）；退出登录；
/// - 修改邮箱 / 修改密码（strings.xml: change_email_title）；
/// - 设备管理（strings.xml: delete_device「删除设备」；服务器无设备端点时隐藏该节）。
///
/// tvOS 不做入口（RootView 维持 NoLoginAccountService 直达媒体库）。
struct AccountView: View {
    @EnvironmentObject private var appState: AppState

    @State private var email = ""
    @State private var password = ""
    @State private var otpCode = ""
    @State private var account: OfficialAccount?
    @State private var devices: [OfficialAccountDevice] = []
    @State private var devicesSupported = false
    @State private var newEmail = ""
    @State private var newPassword = ""
    @State private var isBusy = false
    @State private var otpRequired = false
    @State private var message: String?
    @State private var isTokenInvalid = false

    private var remoteService: RemoteOfficialAccountService? {
        appState.accountService as? RemoteOfficialAccountService
    }

    var body: some View {
        Form {
            if let remoteService, remoteService.isLoggedIn {
                loggedInSections(remoteService)
            } else {
                loginSections(remoteService: remoteService)
            }
            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("官方账号")
        .task { await refresh() }
    }

    // MARK: 未登录

    @ViewBuilder
    private func loginSections(remoteService: RemoteOfficialAccountService?) -> some View {
        Section {
            TextField("邮箱", text: $email)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.emailAddress)
            SecureField("密码", text: $password)
            // 二步验证码（服务器返回 twoFactorRequired 时才出现）。
            if otpRequired {
                TextField("二步验证码", text: $otpCode)
                    .keyboardType(.numberPad)
            }
            Button {
                Task { await doLogin() }
            } label: {
                HStack {
                    if isBusy { ProgressView() }
                    Text(otpRequired ? "登录（含验证码）" : "登录")
                }
            }
            .disabled(email.isEmpty || password.isEmpty || isBusy)

            Button {
                Task { await doRegister() }
            } label: {
                HStack {
                    if isBusy { ProgressView() }
                    Text("注册")
                }
            }
            .disabled(email.isEmpty || password.isEmpty || isBusy)
        } header: {
            Text("登录")
        } footer: {
            Text(isTokenInvalid ? "Token失效，请重新登录。"
                                : "未登录不阻塞任何媒体功能；账号用于资源库同步与多端配置。")
        }
    }

    // MARK: 已登录

    @ViewBuilder
    private func loggedInSections(_ remoteService: RemoteOfficialAccountService) -> some View {
        Section("账号状态") {
            if let account {
                LabeledContent("账号", value: account.displayName)
            }
            if let email = remoteService.email, !email.isEmpty {
                LabeledContent("邮箱", value: email)
            }
            LabeledContent("Token", value: "有效")
            Button(role: .destructive) {
                Task { await doLogout(remoteService) }
            } label: {
                Text("退出登录")
            }
        }

        Section("修改邮箱") {
            TextField("新邮箱", text: $newEmail)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.emailAddress)
            Button("保存邮箱") {
                Task { await doUpdateEmail(remoteService) }
            }
            .disabled(newEmail.trimmingCharacters(in: .whitespaces).isEmpty || isBusy)
        }

        Section("修改密码") {
            SecureField("新密码", text: $newPassword)
            Button("保存密码") {
                Task { await doUpdatePassword(remoteService) }
            }
            .disabled(newPassword.isEmpty || isBusy)
        }

        // 设备管理：服务器无对应端点（fetchDevices 抛错）时隐藏整节。
        if devicesSupported {
            Section("设备管理") {
                if devices.isEmpty {
                    Text("暂无设备记录").foregroundStyle(.secondary)
                }
                ForEach(devices) { device in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(device.name ?? device.deviceID)
                                .font(.body)
                            Text(device.deviceID)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button("删除设备") {
                            Task { await doDeleteDevice(device) }
                        }
                        .font(.footnote)
                        .disabled(isBusy)
                    }
                }
            }
        }
    }

    // MARK: 行为

    private func refresh() async {
        guard let remoteService else { return }
        account = await remoteService.currentAccount()
        // 401/无端点：token 失效语义（strings.xml: token_error）。
        if remoteService.isLoggedIn, account == nil {
            isTokenInvalid = true
        }
        do {
            devices = try await remoteService.fetchDevices()
            devicesSupported = true
        } catch {
            devicesSupported = false
        }
    }

    private func doLogin() async {
        guard let remoteService else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            switch try await remoteService.login(username: email,
                                                 password: password,
                                                 otpCode: otpCode.isEmpty ? nil : otpCode) {
            case .success(let account):
                self.account = account
                otpRequired = false
                isTokenInvalid = false
                message = "登录成功"
                _ = await remoteService.currentAccount()
            case .twoFactorRequired:
                otpRequired = true
                message = "服务器要求二步验证码"
            }
        } catch {
            message = "登录失败：\(error.localizedDescription)"
        }
    }

    private func doRegister() async {
        guard let remoteService else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            account = try await remoteService.register(email: email, password: password)
            message = "注册成功"
        } catch {
            message = "注册失败：\(error.localizedDescription)"
        }
    }

    private func doLogout(_ remoteService: RemoteOfficialAccountService) async {
        isBusy = true
        defer { isBusy = false }
        await remoteService.logout()
        account = nil
        devices = []
        devicesSupported = false
        message = "已退出登录"
    }

    private func doUpdateEmail(_ remoteService: RemoteOfficialAccountService) async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await remoteService.updateEmail(newEmail.trimmingCharacters(in: .whitespaces))
            newEmail = ""
            message = "邮箱已更新"
        } catch {
            message = "修改邮箱失败：\(error.localizedDescription)"
        }
    }

    private func doUpdatePassword(_ remoteService: RemoteOfficialAccountService) async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await remoteService.updatePassword(newPassword)
            newPassword = ""
            message = "密码已更新"
        } catch {
            message = "修改密码失败：\(error.localizedDescription)"
        }
    }

    private func doDeleteDevice(_ device: OfficialAccountDevice) async {
        guard let remoteService else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await remoteService.deleteDevice(device)
            devices.removeAll { $0.id == device.id }
            message = "设备已删除"
        } catch {
            message = "删除设备失败：\(error.localizedDescription)"
        }
    }
}
