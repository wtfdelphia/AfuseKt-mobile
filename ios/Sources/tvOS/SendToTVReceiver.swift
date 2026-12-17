import Foundation
import Network

// MARK: - 接收端（tvOS，batch1 G4；4c-0 架构反转）

/// 接收端（4c-0 反转）：NWListener 广播 `_afusekt-tv._tcp`
/// （TXT `pair=` 6 位配对码）→ 手机主动 POST /payload.json 全量载荷。
/// - 旧形态手机 NWListener 后台挂起 → TV 拉不到；反转后 TV 常驻收数。
/// - 触发链：手机每次 send/sendControl 都 POST 全量（items + control，
///   逐载荷 HMAC sig）→ TV 验签后幂等覆盖（多手机 = last-write-wins，Y2）。
/// - TVHomeView 顶部「来自手机」横排数据源（接收即显示，点按进详情）。
@MainActor
final class SendToTVReceiver: ObservableObject {
    static let shared = SendToTVReceiver()

    /// listener 是否就绪（TV 通道可收）。
    @Published private(set) var isConnecting = false
    /// 手机发来的条目（手机 POST 全量覆盖；保持原序）。
    @Published private(set) var received: [SendPayload] = []

    private var listener: NWListener?

    func start() {
        guard listener == nil else { return }
        // TV 端：首启生成 6 位配对码（App Group UserDefaults 持久化；
        // 随 listener TXT `pair=` 广播，手机发现即自动采用）。
        PairingStore.shared.ensureCode()
        do {
            let newListener = try NWListener(using: .tcp)
            let pairEntry = Data("pair=\(PairingStore.shared.code ?? "")".utf8)
            var txtRecord = Data()
            txtRecord.append(UInt8(pairEntry.count))
            txtRecord.append(pairEntry)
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
        connection.stateUpdateHandler = { state in
            guard case .ready = state else { return }
            // [weak self]：单例本不泄漏，补上免得闭包链吊住实例。
            Task { @MainActor [weak self] in
                self?.beginReceiving(connection)
            }
        }
        connection.start(queue: .main)
    }

    /// 收包循环：累积 buffer 至「请求头 + Content-Length 全字节」再解析
    /// （body 可能跨多次 receive；2 MB 上限防畸形长流）。
    private func beginReceiving(_ connection: NWConnection) {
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
                        self.respond(connection, body: parsed.body)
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

    /// 已解析请求（完整 body；头未齐 / body 未齐返回 nil 继续收）。
    private struct ParsedRequest {
        var body: Data
    }

    /// 极简 HTTP 解析：`\r\n\r\n` 分界 → 请求行取方法 → Content-Length 定 body。
    /// 只服务自家 URLSession POST，不做完整 HTTP 状态机。
    private static func parseRequest(_ buffer: Data) -> ParsedRequest? {
        guard let headerRange = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let headerText = String(data: buffer.subdata(in: 0..<headerRange.lowerBound),
                                      encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        // 请求行合法性（至少「方法 + 目标」两段；方法本身不区分——
        // 只服务自家 POST，GET 也回全量应答语义由调用方决定）。
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        var contentLength = 0
        for line in lines.dropFirst() {
            if line.lowercased().hasPrefix("content-length:") {
                let value = line.dropFirst("content-length:".count)
                    .trimmingCharacters(in: .whitespaces)
                contentLength = Int(value) ?? 0
            }
        }
        let bodyStart = headerRange.upperBound
        guard buffer.count >= bodyStart + contentLength else { return nil }
        return ParsedRequest(body: buffer.subdata(in: bodyStart..<(bodyStart + contentLength)))
    }

    /// 处理请求：解码 → 逐载荷验签 → 应用 → 200 JSON 应答后断连。
    private func respond(_ connection: NWConnection, body: Data) {
        guard let list = SendToTVService.decode(body) else {
            sendResponse(connection, ok: false, reason: "decode")
            return
        }
        var verified = true
        if let keyHex = PairingStore.shared.keyHex {
            // 已配对 TV：逐条目 + 控制载荷必须带有效签名（未签名 / 错签整体拒收）。
            for item in list.items where !item.isSignatureValid(withKeyHex: keyHex) {
                verified = false
                break
            }
            if let control = list.control, !control.isSignatureValid(withKeyHex: keyHex) {
                verified = false
            }
        }
        guard verified else {
            sendResponse(connection, ok: false, reason: "signature")
            return
        }
        applyList(list)
        sendResponse(connection, ok: true, reason: nil)
    }

    private func sendResponse(_ connection: NWConnection, ok: Bool, reason: String?) {
        let body: Data
        if ok {
            body = Data("{\"ok\":true}".utf8)
        } else {
            body = Data("{\"ok\":false,\"reason\":\"\(reason ?? "unknown")\"}".utf8)
        }
        let header = "HTTP/1.1 200 OK\r\n"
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

    /// G10 控制载荷应用（4c-0 全量恢复；验签在 respond 已做）：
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
            guard let fontURLText = control.fontURL,
                  !fontURLText.isEmpty,
                  let url = URL(string: fontURLText) else { return }
            // 文件名过滤：剥离全部 `../` 与斜杠（目录穿越守卫），再 install。
            let safeName = (control.fontName ?? "")
                .replacingOccurrences(of: "../", with: "")
                .replacingOccurrences(of: "/", with: "_")
                .trimmingCharacters(in: .whitespaces)
            guard !safeName.isEmpty else { return }
            TVFontStore.shared.install(name: safeName, url: url)
        case .lines:
            // serverID 核对在 TVLineSync.apply 内（TV 当前服务器同 ID 才应用）。
            TVLineSync.apply(lines: control.lines ?? [], serverID: control.serverID ?? "")
        case .customSections:
            // G15：自定义栏目（含 iOS 预取条目）幂等覆盖；空数组 = 清空隐藏。
            CustomSectionStore.shared.applyRemote(control.customSections ?? [])
        }
    }
}
