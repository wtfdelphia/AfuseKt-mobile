import Foundation
import Network

// MARK: - 接收端（tvOS，batch1 G4；4c-0 架构反转）

/// 接收端（4c-0 反转 + 4c-0S 安全重构）：NWListener 广播 `_afusekt-tv._tcp`
/// （TXT 只带身份 `id=` tvID + `pub=` TV Curve25519 公钥——**不带码**，防同网
/// 伪服务劫持）→ 手机主动 POST /pair.json 配对握手、/payload.json 全量载荷。
/// - 旧形态手机 NWListener 后台挂起 → TV 拉不到；反转后 TV 常驻收数。
/// - 安全链：配对码手机手动输入（错 N 次 regenerate）→ ECDH + HKDF per-phone
///   密钥 → 整包 body 字节 HMAC（X-Afusekt-Sig 头）→ 信封 ts ±窗口 + 单调 seq
///   防重放 → 未知手机/错签 401（手机提示重新配对 + 走播放列表兜底）。
/// - 4c-0T 握手加固：配对只在「配对新手机」2 分钟窗口内受理；码不上线、
///   传 HMAC 证明（双端各自校验）；TV 指纹弹层遥控器「允许」才存钥（挡
///   主动中间人）；payload body ChaChaPoly AEAD（phoneID 走 X-Afusekt-Phone
///   头先路由密钥）；lastSeq per-phoneID 持久化（TV 重启不重放旧全量）。
/// - TVHomeView 顶部「来自手机」横排数据源（接收即显示，点按进详情）。
@MainActor
final class SendToTVReceiver: ObservableObject {
    static let shared = SendToTVReceiver()

    /// listener 是否就绪（TV 通道可收）。
    @Published private(set) var isConnecting = false
    /// 手机发来的条目（手机 POST 全量覆盖；保持原序）。
    @Published private(set) var received: [SendPayload] = []
    /// 待确认配对（🔴 4：TV 弹层「「XX 的 iPhone」请求配对，指纹 XXXX」；
    /// 遥控器「允许」→ confirmPendingPairing(allowed: true) 存钥回应）。
    @Published private(set) var pendingPairing: PendingPairing?

    private var listener: NWListener?
    /// 空闲超时计时器（键 = ObjectIdentifier(connection)）：只连不发的连接
    /// 60s 断开，别永挂（复审 🟡）。
    private var idleTimers: [ObjectIdentifier: DispatchWorkItem] = [:]
    /// 空闲超时时长（秒）。
    private static let idleTimeout: TimeInterval = 60
    /// 待确认配对完整会话（弹层只展示 name/fingerprint；confirm 时取钥与
    /// 连接回应）。新配对请求到达 → 覆盖旧会话（旧连接由手机超时收尾）。
    private var pendingSession: PendingSession?

    /// 待确认配对（弹层展示字段）。
    struct PendingPairing {
        var phoneID: String
        var phoneName: String
        /// SHA256(tvPub‖phonePub) 前 8 位 hex（双端同显供比对）。
        var fingerprint: String
    }

    /// 待确认配对完整会话（内部）。
    private struct PendingSession {
        var phoneID: String
        var phoneName: String
        var phonePublicKeyHex: String
        var tvPublicKeyHex: String
        /// TV 已推导的共享密钥 K（hex）——「允许」时存钥 + 回 tvProof。
        var keyHex: String
        var connection: NWConnection
    }

    func start() {
        guard listener == nil else { return }
        // TV 端：首启确保身份三件套（tvID / Curve25519 密钥对 / 6 位配对码）。
        // TXT 只广播 id= + pub=（码不上 TXT——防劫持，复审项 1）。
        PairingStore.shared.ensureTVIdentity()
        do {
            let newListener = try NWListener(using: .tcp)
            var txtRecord = Data()
            for entry in [Data("id=\(PairingStore.shared.tvID ?? "")".utf8),
                          Data("pub=\(PairingStore.shared.tvPublicKeyHex ?? "")".utf8)] {
                txtRecord.append(UInt8(entry.count))
                txtRecord.append(entry)
            }
            newListener.service = NWListener.Service(name: SendToTVService.tvBonjourName,
                                                     type: SendToTVService.tvBonjourType,
                                                     txtRecord: txtRecord)
            newListener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in
                    self?.handle(connection)
                }
            }
            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isConnecting = (state == .ready)
                }
            }
            self.listener = newListener
            newListener.start(queue: .main)
        } catch {
            self.listener = nil
            self.isConnecting = false
        }
    }

    // MARK: 连接处理

    private func handle(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    // [weak self]：单例本不泄漏，补上免得闭包链吊住实例。
                    self.beginReceiving(connection)
                case .failed, .cancelled:
                    self.cancelIdleTimer(for: connection)
                default:
                    break
                }
            }
        }
        connection.start(queue: .main)
    }

    /// 空闲超时：ready 后 60s 未收完请求即断连（只连不发的连接别永挂）。
    private func startIdleTimer(for connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        cancelIdleTimer(for: connection)
        let timeout = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.idleTimers.removeValue(forKey: key)
            connection.cancel()
        }
        idleTimers[key] = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleTimeout, execute: timeout)
    }

    private func cancelIdleTimer(for connection: NWConnection) {
        if let timer = idleTimers.removeValue(forKey: ObjectIdentifier(connection)) {
            timer.cancel()
        }
    }

    /// 收包循环：累积 buffer 至「请求头 + Content-Length 全字节」再解析
    /// （body 可能跨多次 receive；2 MB 上限防畸形长流）。
    private func beginReceiving(_ connection: NWConnection) {
        startIdleTimer(for: connection)
        var buffer = Data()
        func step() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, complete, error in
                if let data { buffer.append(data) }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard buffer.count < (1 << 21) else {
                        connection.cancel()
                        return
                    }
                    if let parsed = Self.parseRequest(buffer) {
                        self.handle(parsed, connection: connection)
                        return
                    }
                    if complete || error != nil {
                        connection.cancel()
                        return
                    }
                    step()
                }
            }
        }
        step()
    }

    /// 已解析请求（路径 + 方法 + 头 + 完整 body；未齐返回 nil 继续收）。
    private struct ParsedRequest {
        var method: String
        var path: String
        var contentLength: Int
        var signature: String?
        /// 手机身份头（4c-0T：AEAD body 需先按 phoneID 路由密钥再解密）。
        var phoneIDHeader: String?
        var body: Data
    }

    /// 极简 HTTP 解析：`\r\n\r\n` 分界 → 请求行取方法/路径 → 头逐行提取
    /// （Content-Length + 签名头，键小写化）→ body 按 Content-Length 定界。
    /// 只服务自家 URLSession POST，不做完整 HTTP 状态机。
    /// 崩溃守卫（复审项 3）：Content-Length 限 0...2MB——负值免 subdata 非法
    /// Range，超大值免 bodyStart+contentLength 整数溢出 trap。
    private static func parseRequest(_ buffer: Data) -> ParsedRequest? {
        guard let headerRange = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let headerText = String(data: buffer.subdata(in: 0..<headerRange.lowerBound),
                                      encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        // 请求行合法性（至少「方法 + 目标」两段）。
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        var contentLength = 0
        var signature: String?
        var phoneIDHeader: String?
        for line in lines.dropFirst() {
            let lowered = line.lowercased()
            if lowered.hasPrefix("content-length:") {
                let value = line.dropFirst("content-length:".count)
                    .trimmingCharacters(in: .whitespaces)
                contentLength = Int(value) ?? -1
            } else if lowered.hasPrefix("x-afusekt-sig:") {
                signature = line.dropFirst("x-afusekt-sig:".count)
                    .trimmingCharacters(in: .whitespaces)
            } else if lowered.hasPrefix("x-afusekt-phone:") {
                phoneIDHeader = line.dropFirst("x-afusekt-phone:".count)
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        guard (0...(1 << 21)).contains(contentLength) else { return nil }
        let bodyStart = headerRange.upperBound
        guard buffer.count >= bodyStart + contentLength else { return nil }
        return ParsedRequest(method: String(parts[0]),
                             path: String(parts[1]),
                             contentLength: contentLength,
                             signature: signature,
                             phoneIDHeader: phoneIDHeader,
                             body: buffer.subdata(in: bodyStart..<(bodyStart + contentLength)))
    }

    /// 按路径路由：/payload.json → 载荷（仅 POST）；/pair.json → 配对握手
    /// （仅 POST）；其余 400（复审项 3：只接受 POST 两个端点）。
    private func handle(_ request: ParsedRequest, connection: NWConnection) {
        cancelIdleTimer(for: connection)
        switch request.path {
        case SendToTVService.payloadPath:
            guard request.method == "POST" else {
                sendResponse(connection, status: 400, body: reasonJSON("method"))
                return
            }
            respondPayload(request, connection: connection)
        case SendToTVService.pairPath:
            guard request.method == "POST" else {
                sendResponse(connection, status: 400, body: reasonJSON("method"))
                return
            }
            respondPairing(request, connection: connection)
        default:
            sendResponse(connection, status: 400, body: reasonJSON("path"))
        }
    }

    /// /payload.json 处理：phoneID 头路由 → AEAD 解密 → per-phone 密钥 →
    /// 整包 HMAC 验签（明文 body 字节）→ ts 窗口 + 单调 seq 防重放 → 应用。
    /// 状态码语义（复审项 6）：401 = 未知手机 / 错签（手机提示重新配对）；
    /// 400 = 时钟偏差 / 解析失败；200 = 应用（含重放幂等 no-op）。
    private func respondPayload(_ request: ParsedRequest, connection: NWConnection) {
        // ① body 解密：有 X-Afusekt-Phone 头（新手机）→ 按头路由密钥先做
        //    AEAD 解密（信封 phoneID 解密前读不到）；无头（旧明文 body）→
        //    直接解码，phoneID 退回信封字段。
        var phoneID = request.phoneIDHeader ?? ""
        var plainBody = request.body
        if !phoneID.isEmpty, let headerKeyHex = PairingStore.shared.keyForPhone(phoneID) {
            plainBody = PairingStore.openBody(request.body, keyHex: headerKeyHex) ?? request.body
        }
        guard let list = SendToTVService.decode(plainBody) else {
            sendResponse(connection, status: 400, body: reasonJSON("decode"))
            return
        }
        // ② per-phone 密钥路由（复审项 7：未知手机 → 401 重新配对）。
        if phoneID.isEmpty { phoneID = list.phoneID ?? "" }
        guard !phoneID.isEmpty,
              let keyHex = PairingStore.shared.keyForPhone(phoneID) else {
            sendResponse(connection, status: 401, body: reasonJSON("unknown-phone"))
            return
        }
        // ③ 签名算在明文 body 字节上（复审项 4——不依赖重编码确定性）。
        guard let signature = request.signature,
              PairingStore.hmacHex(plainBody, keyHex: keyHex) == signature else {
            sendResponse(connection, status: 401, body: reasonJSON("signature"))
            return
        }
        // ④ ts 窗口 + 单调 seq（复审项 5 防重放；旧载荷不再覆盖新载荷；
        //    🟠 lastSeq per-phoneID 持久化——TV 重启不再 10 分钟内重放旧全量）。
        guard let ts = list.ts,
              abs(ts - Date().timeIntervalSince1970) <= SendToTVService.tsWindow else {
            sendResponse(connection, status: 400, body: reasonJSON("clock"))
            return
        }
        let seq = list.seq ?? 0
        if seq <= PairingStore.shared.lastSeq(forPhone: phoneID) {
            // 已接受过同序或更高载荷——幂等 no-op 按成功处理（重放截获无害）。
            sendResponse(connection, status: 200, body: reasonJSON("replay"))
            return
        }
        PairingStore.shared.noteSeq(seq, forPhone: phoneID)
        applyList(list)
        sendResponse(connection, status: 200, body: reasonJSON(nil))
    }

    /// /pair.json 处理（4c-0T 握手）：
    /// ① 配对窗口——仅「配对新手机」后 2 分钟内受理（🔴 1）；
    /// ② TV 公钥自检——手机声明的 tvPub 必须等于本机 pub（TXT 伪服务防线）；
    /// ③ 证明校验——用**当前码**推 K 比对 HMAC（码不上线；错证明计数 +1，
    ///    达上限 regenerate，🔴 3 + 暴破限次）；
    /// ④ 指纹弹层——TVHomeView 显示「「XX 的 iPhone」请求配对，指纹 XXXX」，
    ///    遥控器「允许」→ confirmPendingPairing(allowed: true) 存钥 + 回
    ///    tvProof（🔴 4，挡主动中间人）。连接挂起等确认（手机侧 150s 超时）。
    private func respondPairing(_ request: ParsedRequest, connection: NWConnection) {
        guard let pair = try? JSONDecoder().decode(PairRequest.self, from: request.body),
              !pair.phoneID.isEmpty,
              !pair.phonePublicKey.isEmpty,
              !pair.proof.isEmpty else {
            sendResponse(connection, status: 400, body: reasonJSON("decode"))
            return
        }
        // ① 配对窗口（🔴 1）。
        guard PairingStore.shared.pairingWindowOpen else {
            sendResponse(connection, status: 400, body: reasonJSON("window"))
            return
        }
        // ② TV 公钥自检。
        guard pair.tvPublicKey == (PairingStore.shared.tvPublicKeyHex ?? "") else {
            sendResponse(connection, status: 400, body: reasonJSON("pub"))
            return
        }
        // ③ 证明校验（K 由当前码推导；错证明计数 +1 持久化）。
        guard let keyHex = PairingStore.shared.verifyPairProof(phoneID: pair.phoneID,
                                                               phonePublicKeyHex: pair.phonePublicKey,
                                                               proof: pair.proof) else {
            sendResponse(connection, status: 400, body: reasonJSON("proof"))
            return
        }
        // ④ 指纹弹层挂起——等遥控器确认（不在此回包）。
        let phoneName = pair.phoneName.isEmpty ? "iPhone" : pair.phoneName
        pendingSession = PendingSession(phoneID: pair.phoneID,
                                        phoneName: phoneName,
                                        phonePublicKeyHex: pair.phonePublicKey,
                                        tvPublicKeyHex: pair.tvPublicKey,
                                        keyHex: keyHex,
                                        connection: connection)
        pendingPairing = PendingPairing(phoneID: pair.phoneID,
                                        phoneName: phoneName,
                                        fingerprint: PairingStore.fingerprintHex(
                                            tvPublicKeyHex: pair.tvPublicKey,
                                            phonePublicKeyHex: pair.phonePublicKey))
    }

    /// 遥控器确认待配对（🔴 4：TVHomeView 弹层按钮）。
    /// allowed：存 per-phone 密钥 + 名称 → 用即焊（regenerate + 关窗，🔴 2）
    /// → 回 200 + tvProof（手机校验通过才存钥）。denied：回 400 "cancelled"。
    func confirmPendingPairing(allowed: Bool) {
        guard let session = pendingSession else { return }
        pendingSession = nil
        pendingPairing = nil
        if allowed {
            PairingStore.shared.rememberPhone(session.phoneID,
                                              name: session.phoneName,
                                              keyHex: session.keyHex)
            // 码用即焊：成功一次即 regenerate + 关闭窗口（🔴 2）。
            PairingStore.shared.regenerateCode()
            PairingStore.shared.closePairingWindow()
            let tvProof = PairingStore.hmacHex(
                PairingStore.pairProofMessage(prefix: "pair-tv",
                                              phoneID: session.phoneID,
                                              phonePublicKeyHex: session.phonePublicKeyHex,
                                              tvPublicKeyHex: session.tvPublicKeyHex),
                keyHex: session.keyHex)
            sendResponse(session.connection, status: 200,
                         body: pairResponseJSON(tvProof: tvProof))
        } else {
            sendResponse(session.connection, status: 400, body: reasonJSON("cancelled"))
        }
    }

    /// 配对成功应答：{"ok":true,"tvProof":"…"}。
    private func pairResponseJSON(tvProof: String) -> Data {
        Data("{\"ok\":true,\"tvProof\":\"\(tvProof)\"}".utf8)
    }

    private func reasonJSON(_ reason: String?) -> Data {
        if let reason {
            return Data("{\"ok\":false,\"reason\":\"\(reason)\"}".utf8)
        }
        return Data("{\"ok\":true}".utf8)
    }

    private func sendResponse(_ connection: NWConnection, status: Int, body: Data) {
        let statusText: String
        switch status {
        case 200: statusText = "OK"
        case 401: statusText = "Unauthorized"
        default: statusText = "Bad Request"
        }
        let header = "HTTP/1.1 \(status) \(statusText)\r\n"
            + "Content-Type: application/json\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Connection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// 应用载荷：条目整体覆盖 + 控制载荷幂等应用。
    /// Y2：多手机并发 POST → last-write-wins（后到覆盖先到，不合并）——
    /// 写侧语义注释同设于 SendToTVHost.sendControl。
    private func applyList(_ list: SendPayloadList) {
        received = list.items
        if let control = list.control {
            applyControl(control)
        }
    }

    /// G10 控制载荷应用（4c-0 全量恢复；验签在 respondPayload 已做）：
    /// - sections：栏目显隐；
    /// - font：下载字体（文件名先过滤 `../` 防目录穿越）；
    /// - lines：仅 serverID 与 TV 当前服务器一致才应用；
    /// - customSections：自定义栏目 + 预取条目（销 receiver:140 TODO(G10-pairing)）。
    private func applyControl(_ control: TVControlPayload) {
        switch control.kind {
        case .sections:
            if let keys = control.visibleSections {
                TVSectionStore.shared.apply(keys)
            }
        case .font:
            // fontURL 限定 https（明文通道之外的下载源加密，复审 🟡）。
            guard let fontURLText = control.fontURL,
                  let url = URL(string: fontURLText),
                  url.scheme == "https" else { return }
            // 文件名取 lastPathComponent（剥目录）+ 显式拒绝 "."/".."（穿越守卫）。
            let trimmedName = (control.fontName ?? "").trimmingCharacters(in: .whitespaces)
            let baseName = trimmedName.components(separatedBy: "/").last ?? ""
            guard !baseName.isEmpty, baseName != ".", baseName != ".." else { return }
            TVFontStore.shared.install(name: baseName, url: url)
        case .lines:
            // serverID 核对在 TVLineSync.apply 内（TV 当前服务器同 ID 才应用）。
            TVLineSync.apply(lines: control.lines ?? [], serverID: control.serverID ?? "")
        case .customSections:
            // G15：自定义栏目（含 iOS 预取条目）幂等覆盖；空数组 = 清空隐藏。
            CustomSectionStore.shared.applyRemote(control.customSections ?? [])
        }
    }
}
