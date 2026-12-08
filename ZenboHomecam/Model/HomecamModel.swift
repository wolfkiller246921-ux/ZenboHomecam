import Combine
import UIKit

enum LinkPhase: Equatable {
    case idle
    case contacting
    case authenticated
    case calling
    case robotReady
    case answered
    case failed(String)

    var title: String {
        switch self {
        case .idle: return "未连接"
        case .contacting: return "正在连接"
        case .authenticated: return "已认证，可以呼叫"
        case .calling: return "已发出 call，等待机器人"
        case .robotReady: return "收到 receive_call_ready"
        case .answered: return "收到 answer_signal"
        case .failed: return "失败"
        }
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}

@MainActor
final class HomecamModel: ObservableObject {
    @Published var settings: AppSettings
    @Published var phase: LinkPhase = .idle
    @Published var logs: [LogLine] = []
    @Published var cusId: String = FakeCloudIdentity.cusId
    @Published var robotNickname: String = "Zenbo"
    @Published var signalNote: String = "Phase 1 只做到信令。接通后也不会出画面。"
    @Published var currentRoom: String?
    @Published var lastInboundSignaling: String = "还没有 send_msg_client"
    @Published var outboundSignaling: String = "{\"type\":\"candidate\",\"phase\":2,\"stub\":true}"

    private var client: EngineIO3Client?
    private let media = MediaSignalingStub()
    private var connectTask: Task<Void, Never>?
    private var connectGeneration = UUID()
    private var authContinuation: CheckedContinuation<Void, Error>?
    private var intentionalClose = false

    init() {
        settings = AppSettings.load()
        if EngineIOCodec.selfCheck() {
            log("EIO3 编解码自检通过", .info)
        } else {
            log("EIO3 编解码自检失败", .error)
        }
        log("Phase 1：登录 → authentication → call。画面和转头/行走还没接。", .info)
        media.send = { [weak self] payload in
            Task { @MainActor in
                self?.client?.emit(event: "send_msg", args: [payload])
            }
        }
    }

    var canCall: Bool {
        phase == .authenticated && !settings.robotUID.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var isInCall: Bool {
        switch phase {
        case .calling, .robotReady, .answered: return true
        default: return false
        }
    }

    var connectTitle: String {
        switch phase {
        case .idle: return "连接"
        case .contacting: return "连接中"
        case .failed: return "重试"
        case .authenticated, .calling, .robotReady, .answered: return "断开"
        }
    }

    var failureMessage: String? {
        if case .failed(let message) = phase { return message }
        return nil
    }

    func persistSettings() {
        settings.save()
    }

    func toggleConnection() {
        switch phase {
        case .idle, .failed:
            connect()
        case .contacting, .authenticated, .calling, .robotReady, .answered:
            disconnect()
        }
    }

    func connect() {
        guard phase == .idle || phase.isFailed else { return }
        connectTask?.cancel()
        let generation = UUID()
        connectGeneration = generation
        intentionalClose = false
        phase = .contacting
        signalNote = "正在登录假云端"
        connectTask = Task { [weak self] in
            await self?.performConnect(generation: generation)
        }
    }

    func disconnect() {
        connectGeneration = UUID()
        connectTask?.cancel()
        connectTask = nil
        authContinuation?.resume(throwing: CancellationError())
        authContinuation = nil
        intentionalClose = true
        if currentRoom != nil {
            sendHangup()
        }
        currentRoom = nil
        UIApplication.shared.isIdleTimerDisabled = false
        let socket = client
        client = nil
        phase = .idle
        signalNote = "已断开"
        log("已断开", .info)
        // Give the hangup frame a moment to leave before the socket is torn down.
        Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            socket?.close()
        }
    }

    func startCall() {
        guard canCall, let client else { return }
        let robot = settings.robotUID.trimmingCharacters(in: .whitespaces)
        let room = CallSignaling.roomName()
        let extra = CallSignaling.extraJSON(style: settings.callStyle, cusId: cusId, robotUID: robot)
        currentRoom = room
        phase = .calling
        signalNote = "房间 \(room)。假云端应把 gcm_action=rtc_phone_call 推给机器人。"
        UIApplication.shared.isIdleTimerDisabled = true
        client.emit(event: "call", args: [robot, room, extra, NSNull()])
    }

    func hangup() {
        sendHangup()
        currentRoom = nil
        UIApplication.shared.isIdleTimerDisabled = false
        if phase != .idle && !phase.isFailed {
            phase = client == nil ? .idle : .authenticated
        }
        signalNote = "已挂断"
    }

    func sendPhase2Stub() {
        let text = outboundSignaling.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, client != nil, phase != .idle, phase != .contacting else { return }
        media.sendMsg(text)
    }

    func noteBackground() {
        guard isInCall else { return }
        log("App 不在前台，Socket.IO 可能被系统挂起。Phase 1 请保持前台。", .error)
    }

    private func sendHangup() {
        guard let client, let room = currentRoom else { return }
        let robot = settings.robotUID.trimmingCharacters(in: .whitespaces)
        client.emit(event: "hangup", args: [robot, room])
    }

    private func performConnect(generation: UUID) async {
        let endpoint: CloudEndpoint
        do {
            endpoint = try CloudEndpoint(settings: settings)
        } catch {
            fail(generation, error.localizedDescription)
            return
        }
        log("目标 \(endpoint.displayBase)", .info)
        if settings.domainOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            log("直连 IP，手机不用改 DNS。证书仍要信任自签或安装 CA。", .info)
        } else {
            log("使用域名 \(endpoint.host)。手机 DNS 必须把这个名字指到假云端。", .info)
        }
        let api = FakeCloudAPI(endpoint: endpoint, trustSelfSigned: settings.trustSelfSigned)
        do {
            let login = try await api.login()
            guard stillCurrent(generation) else { return }
            cusId = login.cusId
            log("登录 \(login.raw)", .inbound)
            if login.cusId != FakeCloudIdentity.cusId || login.ticket != FakeCloudIdentity.userTicket {
                log("登录返回的身份和 mock 常量不一致：cus=\(login.cusId) ticket=\(login.ticket)", .error)
            } else {
                log("身份 cus=\(login.cusId) ticket=\(login.ticket)", .info)
            }

            var jwToken: String?
            do {
                let rtc = try await api.registerRtc(ticket: login.ticket)
                guard stillCurrent(generation) else { return }
                jwToken = rtc.jwToken
                log("RtcUids cusId=\(rtc.cusId) id=\(rtc.id) jwToken=\(rtc.jwToken)", .inbound)
            } catch {
                guard stillCurrent(generation) else { return }
                log("RtcUids 注册失败，认证包里不带 jwToken：\(error.localizedDescription)", .error)
            }

            do {
                let robots = try await api.listRobots(ticket: login.ticket)
                guard stillCurrent(generation) else { return }
                if let first = robots.first {
                    settings.robotUID = first.robotuid
                    robotNickname = first.nickname ?? "Zenbo"
                    settings.save()
                    log("listrobot \(first.robotuid) \(first.nickname ?? "") \(first.status ?? "")", .inbound)
                } else {
                    log("listrobot 是空的，继续用 \(settings.robotUID)", .error)
                }
            } catch {
                guard stillCurrent(generation) else { return }
                log("listrobot 失败，继续用 \(settings.robotUID)：\(error.localizedDescription)", .error)
            }

            do {
                let profile = try await api.userProfile(cusId: login.cusId, ticket: login.ticket)
                guard stillCurrent(generation) else { return }
                if let uid = profile.robotUID {
                    log("资料绑定 robotuid=\(uid) \(profile.robotNickname ?? "")", .inbound)
                } else {
                    log("资料里没有 relationshipwithfamily.robotuid：\(profile.preview)", .error)
                }
            } catch {
                guard stillCurrent(generation) else { return }
                log("读取用户资料失败：\(error.localizedDescription)", .error)
            }

            let socket = EngineIO3Client(endpoint: endpoint, trustSelfSigned: settings.trustSelfSigned)
            socket.onLog = { [weak self] message in
                Task { @MainActor in
                    self?.absorb(message)
                }
            }
            socket.onEvent = { [weak self] name, args in
                Task { @MainActor in
                    self?.handle(event: name, args: args, generation: generation)
                }
            }
            socket.onDisconnect = { [weak self] reason in
                Task { @MainActor in
                    guard let self, self.connectGeneration == generation, !self.intentionalClose else { return }
                    self.fail(generation, "信令断开：\(reason)")
                }
            }
            client = socket
            signalNote = "登录完成，正在连接 Socket.IO"
            try await socket.connect()
            guard stillCurrent(generation) else { return }
            signalNote = "Socket 已连接，等待 authenticated"
            try await waitAuthenticated(
                generation: generation,
                body: CallSignaling.authenticationBody(
                    cusId: login.cusId,
                    ticket: login.ticket,
                    jwToken: jwToken
                )
            )
            guard stillCurrent(generation) else { return }
            phase = .authenticated
            signalNote = "可以点看家/呼叫。机器人进官方来电界面才算这条链路通。"
            log("authenticated，可以呼叫 \(settings.robotUID)", .inbound)
        } catch {
            guard stillCurrent(generation) else { return }
            fail(generation, error.localizedDescription)
        }
    }

    private func waitAuthenticated(generation: UUID, body: [String: Any]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            authContinuation = continuation
            client?.emit(event: "authentication", args: [body])
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard self.connectGeneration == generation, let waiter = self.authContinuation else { return }
                self.authContinuation = nil
                waiter.resume(throwing: CloudError("10 秒内没有 authenticated"))
            }
        }
    }

    private func handle(event name: String, args: [Any], generation: UUID) {
        guard connectGeneration == generation else { return }
        log("← \(name) \(describe(args))", .inbound)
        switch name {
        case "authenticated":
            let waiter = authContinuation
            authContinuation = nil
            waiter?.resume()
        case "receive_call_ready":
            guard currentRoom != nil else { return }
            phase = .robotReady
            signalNote = "机器人已回报 ready。Phase 2 才会在这里发 offer。"
        case "answer_signal":
            guard currentRoom != nil else { return }
            phase = .answered
            signalNote = "信令层已接通。还没有视频，也还不能转头。"
        case "answer_client_ready":
            signalNote = "收到 answer_client_ready。Phase 2 用它作为可以建流的信号。"
        case "hangup":
            currentRoom = nil
            UIApplication.shared.isIdleTimerDisabled = false
            if client != nil {
                phase = .authenticated
            }
            signalNote = "对端挂断"
        case "send_msg_client":
            let text = args.first as? String ?? describe(args)
            lastInboundSignaling = text
            media.receiveSendMsgClient(text)
        case "unauthorized":
            fail(generation, "服务器返回 unauthorized")
        case "error":
            signalNote = "socket.io error"
        default:
            break
        }
    }

    private func fail(_ generation: UUID, _ message: String) {
        guard connectGeneration == generation else { return }
        // Bump first so a continuation resumed below cannot re-enter fail().
        connectGeneration = UUID()
        let waiter = authContinuation
        authContinuation = nil
        waiter?.resume(throwing: CloudError(message))
        intentionalClose = true
        client?.close()
        client = nil
        currentRoom = nil
        UIApplication.shared.isIdleTimerDisabled = false
        phase = .failed(message)
        signalNote = message
        log(message, .error)
    }

    private func stillCurrent(_ generation: UUID) -> Bool {
        connectGeneration == generation && !Task.isCancelled
    }

    private func absorb(_ message: String) {
        if message.hasPrefix("!") {
            log(String(message.dropFirst()), .error)
        } else if message.hasPrefix("→") {
            log(message, .outbound)
        } else {
            log(message, .info)
        }
    }

    private func log(_ text: String, _ kind: LogKind) {
        let formatter = Self.clock
        let line = LogLine(time: formatter.string(from: Date()), text: clip(text), kind: kind)
        logs.append(line)
        if logs.count > 300 {
            logs.removeFirst(logs.count - 300)
        }
    }

    private func clip(_ text: String) -> String {
        if text.count <= 500 { return text }
        return String(text.prefix(500)) + "…"
    }

    private func describe(_ args: [Any]) -> String {
        guard JSONSerialization.isValidJSONObject(args),
              let data = try? JSONSerialization.data(withJSONObject: args),
              let text = String(data: data, encoding: .utf8) else {
            return String(describing: args)
        }
        return text
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}
