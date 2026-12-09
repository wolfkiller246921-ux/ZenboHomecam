import Combine
import UIKit
import WebRTC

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
    @Published var remoteVideoTrack: RTCVideoTrack?
    @Published var dataChannelReady = false
    @Published var fastMove = true
    @Published var speakerOn = false
    @Published var videoStats = VideoStats()
    /// Set when the robot reports `status_battery_charging`. The official app
    /// refuses to drive then and shows 充电中无法移动.
    @Published var robotCharging = false
    @Published var robotNotice: String?

    private var client: EngineIO3Client?
    private var mediaSession: HomecamMediaSession?
    private var connectTask: Task<Void, Never>?
    private var connectGeneration = UUID()
    private var authContinuation: CheckedContinuation<Void, Error>?
    private var intentionalClose = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init() {
        settings = AppSettings.load()
        if EngineIOCodec.selfCheck() {
            log("EIO3 编解码自检通过", .info)
        } else {
            log("EIO3 编解码自检失败", .error)
        }
        log("看家会发 offer，并在数据通道上按住转头、行走。不要同时开 8765。", .info)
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
        closeMedia()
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
        let strategy = MediaStrategy.at(settings.strategy)
        currentRoom = room
        phase = .calling
        UIApplication.shared.isIdleTimerDisabled = true
        ensureMediaSession()
        log("本次策略 \(strategy.title)：\(strategy.detail)", .info)
        // The robot may blacklist a caller right after a hangup, so the pre-call
        // hangup is a switch, not a default.
        if settings.hangupBeforeCall {
            client.emit(event: "hangup", args: [robot, room])
            signalNote = "房间 \(room)。先清掉残留会话，1 秒后呼叫…"
            log("呼叫前先挂断一次（开关已开）", .info)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, self.phase == .calling, let socket = self.client else { return }
                self.emitCall(on: socket, robot: robot, room: room)
                self.signalNote = "房间 \(room)。假云端应把 gcm_action=rtc_phone_call 推给机器人。"
            }
        } else {
            emitCall(on: client, robot: robot, room: room)
            signalNote = "房间 \(room)。假云端应把 gcm_action=rtc_phone_call 推给机器人。"
        }
    }

    private func emitCall(on socket: EngineIO3Client, robot: String, room: String) {
        let extra = CallSignaling.extraJSON(style: settings.callStyle, cusId: cusId, robotUID: robot)
        socket.emit(event: "call", args: [robot, room, extra, NSNull()])
    }

    func hangup() {
        sendHangup()
        closeMedia()
        currentRoom = nil
        speakerOn = false
        robotCharging = false
        robotNotice = nil
        UIApplication.shared.isIdleTimerDisabled = false
        if phase != .idle && !phase.isFailed {
            phase = client == nil ? .idle : .authenticated
        }
        signalNote = "已挂断"
    }

    func holdHead(_ command: String) {
        mediaSession?.sendCommand(DataChannelCommands.plain(command))
    }

    func releaseHead() {
        mediaSession?.sendCommand(DataChannelCommands.plain(DataChannelCommands.Head.stop))
    }

    func holdMove(_ key: String, slow: DataChannelCommands.Velocity, fast: DataChannelCommands.Velocity) {
        let velocity = fastMove ? fast : slow
        mediaSession?.sendCommand(DataChannelCommands.wrapped(key, velocity: velocity))
    }

    /// Joystick drive: the stick decides the speed by how far it is pushed,
    /// unless the tortoise button caps it.
    func drive(_ key: String, slow: DataChannelCommands.Velocity, fast: DataChannelCommands.Velocity, fastMode: Bool) {
        guard !robotCharging else {
            log("充电中，未发送 \(key)", .error)
            return
        }
        let useFast = fastMode && fastMove
        mediaSession?.sendCommand(DataChannelCommands.wrapped(key, velocity: useFast ? fast : slow))
    }

    func releaseMove() {
        mediaSession?.sendCommand(DataChannelCommands.plain(DataChannelCommands.Body.stop))
    }

    func resetHead() {
        mediaSession?.sendCommand(DataChannelCommands.plain(DataChannelCommands.Head.reset))
    }

    func takePicture() {
        mediaSession?.sendCommand(DataChannelCommands.plain(DataChannelCommands.Action.takePicture))
    }

    func toggleFastMove() {
        fastMove.toggle()
    }

    /// Starts muted, like the official app. The speaker button opens it.
    func toggleSpeaker() {
        speakerOn.toggle()
        mediaSession?.setSpeaker(speakerOn)
        log("喇叭 \(speakerOn ? "开" : "关")", .info)
    }

    /// The two pills in the official top bar re-dial with the other call type.
    func switchCallStyle(to style: CallStyle) {
        guard settings.callStyle != style else { return }
        settings.callStyle = style
        settings.save()
        log("切换到\(style.title)，重新拨号", .info)
        hangup()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            self?.startCall()
        }
    }

    func noteBackground() {
        guard isInCall else { return }
        log("App 不在前台，已申请后台时间尽量保住连接（约 30 秒）", .error)
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            Task { @MainActor in self?.endBackgroundTask() }
        }
    }

    func noteForeground() {
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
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
            signalNote = "机器人已就绪，正在发送 offer。"
            ensureMediaSession()
            mediaSession?.startOfferIfNeeded()
        case "answer_signal":
            guard currentRoom != nil else { return }
            phase = .answered
            signalNote = "收到 answer_signal。画面和遥控走这条 WebRTC，不走 8765。"
        case "answer_client_ready":
            signalNote = "收到 answer_client_ready，开始建流。"
            ensureMediaSession()
            mediaSession?.startOfferIfNeeded()
        case "hangup":
            closeMedia()
            currentRoom = nil
            UIApplication.shared.isIdleTimerDisabled = false
            if client != nil {
                phase = .authenticated
            }
            signalNote = "对端挂断"
        case "send_msg_client":
            let text = signalingText(args)
            ensureMediaSession()
            mediaSession?.receive(text)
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
        closeMedia()
        client?.close()
        client = nil
        currentRoom = nil
        UIApplication.shared.isIdleTimerDisabled = false
        phase = .failed(message)
        signalNote = message
        log(message, .error)
    }

    private func ensureMediaSession() {
        guard mediaSession == nil else { return }
        let session = HomecamMediaSession(
            strategy: MediaStrategy.at(settings.strategy),
            useStun: settings.useStun
        )
        session.onSend = { [weak self] payload in
            Task { @MainActor in
                self?.client?.emit(event: "send_msg", args: [payload])
            }
        }
        session.onLog = { [weak self] line in
            Task { @MainActor in
                self?.log(line, .info)
            }
        }
        session.onVideoTrack = { [weak self] track in
            Task { @MainActor in
                self?.remoteVideoTrack = track
                if track != nil {
                    self?.signalNote = "已接到机器人画面。按住转头或行走，松开即停。"
                }
            }
        }
        session.capVideo = settings.limitVideoQuality
        session.preferH264 = settings.preferH264
        session.onDataChannelOpen = { [weak self] open in
            Task { @MainActor in
                self?.dataChannelReady = open
                self?.log(open ? "数据通道已开 sdk_user" : "数据通道已关闭", open ? .info : .error)
                if open {
                    self?.signalNote = "数据通道已开。按住转头或行走，松开即停。"
                }
            }
        }
        session.onStatus = { [weak self] text in
            Task { @MainActor in
                self?.handleRobotStatus(text)
            }
        }
        session.onStats = { [weak self] stats in
            Task { @MainActor in
                self?.videoStats = stats
            }
        }
        mediaSession = session
    }

    /// The robot reports charging over the data channel, and the official app
    /// blocks movement while it is plugged in.
    private func handleRobotStatus(_ text: String) {
        if text.contains("status_battery_charging") {
            robotCharging = true
            robotNotice = "Zenbo 正在充电，无法移动"
            log("机器人报告：正在充电，已禁止行走", .error)
        } else if text.contains("STATUS_NO_CHARGE") {
            robotCharging = false
            robotNotice = nil
            log("机器人报告：已拔掉充电", .info)
        } else if text.contains("STATUS_BATTERY_CHARGING_BY_DOCKING") {
            robotCharging = true
            robotNotice = "Zenbo 正在充电座上，无法移动"
            log("机器人报告：在充电座上", .error)
        } else if text.contains("obstacle_warning_for_control") {
            robotNotice = "前方有障碍"
            log("机器人报告：前方有障碍", .error)
        }
    }

    private func closeMedia() {
        if dataChannelReady {
            mediaSession?.sendCommand(DataChannelCommands.plain(DataChannelCommands.Head.stop))
            mediaSession?.sendCommand(DataChannelCommands.plain(DataChannelCommands.Body.stop))
        }
        mediaSession?.close()
        mediaSession = nil
        remoteVideoTrack = nil
        dataChannelReady = false
    }

    private func signalingText(_ args: [Any]) -> String {
        if let text = args.first as? String { return text }
        if let first = args.first, JSONSerialization.isValidJSONObject(first),
           let data = try? JSONSerialization.data(withJSONObject: first),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return describe(args)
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
        let line = LogLine(time: formatter.string(from: Date()), text: clip(text), fullText: text, kind: kind)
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
