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

    /// 自动重连只在"不该有通话"的状态下做。
    var isFailedOrIdle: Bool {
        switch self {
        case .idle, .failed: return true
        default: return false
        }
    }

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

/// Where the call itself is. Kept apart from `LinkPhase`: one is about the
/// signalling socket, the other about the call the user started.
///
/// `.connected` needs real evidence — ICE connected *and* a remote video track.
/// The fake cloud sends `answer_signal` on its own, so that event proves nothing.
enum CallStage: Equatable {
    case idle
    case dialing
    case robotReady
    case connected
    /// Robot answered but no picture after eight seconds. Keep waiting.
    case mediaTimeout
    case failed(String)

    /// The waiting screen: dialling, robot answered, or answered without video.
    var isWaiting: Bool {
        switch self {
        case .dialing, .robotReady, .mediaTimeout: return true
        case .idle, .connected, .failed: return false
        }
    }

    var showsCallScreen: Bool {
        if case .connected = self { return true }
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

    // MARK: - Call state

    @Published var stage: CallStage = .idle
    /// Shown on the idle screen and on the waiting screen: why the call stopped
    /// or what is still missing. Cleared when a new call starts.
    @Published var callIssue: String?
    /// Set when the outgoing `call` is actually emitted; the waiting screen
    /// counts up from here.
    @Published var dialStartedAt: Date?
    /// Set when the call really connects; the in-call timer counts from here.
    @Published var connectedAt: Date?
    @Published var iceConnected = false
    @Published var micOn = false
    @Published var localVideoTrack: RTCVideoTrack?
    @Published var localCameraOn = true
    @Published var recording = false
    @Published var recordStartedAt: Date?

    private var answerTimer: Task<Void, Never>?
    private var mediaTimer: Task<Void, Never>?
    private var dropTimer: Task<Void, Never>?
    /// Bumped by every hangup, so a pending re-dial can tell it was overtaken.
    private var hangupSerial = 0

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
        log("看家会发 offer，并在数据通道上按住转头、行走。", .info)
    }

    var canCall: Bool {
        phase == .authenticated && !settings.robotUID.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// True from the moment the call is emitted until it is torn down. Drives
    /// the keep-awake flag and the background task.
    var isInCall: Bool {
        stage != .idle
    }

    /// The two entry buttons and the tab bar are hidden while this is true.
    var inCallFlow: Bool {
        stage.isWaiting || stage.showsCallScreen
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
        cancelTimers()
        if currentRoom != nil {
            sendHangup()
        }
        closeMedia()
        currentRoom = nil
        resetCallState()
        stage = .idle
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

    func startCall(style: CallStyle) {
        guard canCall, let client else { return }
        settings.callStyle = style
        settings.save()
        let robot = settings.robotUID.trimmingCharacters(in: .whitespaces)
        let room = CallSignaling.roomName()
        let strategy = MediaStrategy.at(settings.strategy)
        cancelTimers()
        resetCallState()
        currentRoom = room
        phase = .calling
        stage = .dialing
        UIApplication.shared.isIdleTimerDisabled = true
        ensureMediaSession()
        log("开始\(style.title)，策略 \(strategy.title)", .info)
        if style == .videoCall {
            log("视频电话：机器人不在桌面时，要有人点它屏幕上「接听」或说「接听」", .info)
        }
        // The robot may blacklist a caller right after a hangup, so the pre-call
        // hangup is a switch, not a default.
        if settings.hangupBeforeCall {
            client.emit(event: "hangup", args: [robot, room])
            signalNote = "房间 \(room)。先清掉残留会话，1 秒后呼叫…"
            log("呼叫前先挂断一次（开关已开）", .info)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, self.stage == .dialing, let socket = self.client else { return }
                self.emitCall(on: socket, robot: robot, room: room)
                self.signalNote = "房间 \(room)。等 receive_call_ready。"
                self.armAnswerTimer()
            }
        } else {
            emitCall(on: client, robot: robot, room: room)
            signalNote = "房间 \(room)。等 receive_call_ready。"
            armAnswerTimer()
        }
    }

    private func emitCall(on socket: EngineIO3Client, robot: String, room: String) {
        let extra = CallSignaling.extraJSON(style: settings.callStyle, cusId: cusId, robotUID: robot)
        socket.emit(event: "call", args: [robot, room, extra, NSNull()])
        dialStartedAt = Date()
    }

    private func resetCallState() {
        callIssue = nil
        dialStartedAt = nil
        connectedAt = nil
        iceConnected = false
        micOn = false
        // 【2026-12-10 用户要求】看家进来默认静音；视频电话仍然默认开，
        // 否则一接起来听不到人说话（0.5.1 是为了修那个才改成 true 的）。
        speakerOn = (settings.callStyle == .videoCall)
        // 【2026-12-10 修"图标显示静音但其实有声"】
        // 会话对象自己有一份 speakerOn（默认 true），offer 里的 audio_media_status
        // 和远端音轨的 isEnabled 取的都是**它**那份，不是这里的 model.speakerOn。
        // 不同步的话：界面显示静音、实际在出声，要点两下才真静音。
        mediaSession?.speakerOn = speakerOn
        // 【2026-12-15】麦克风也同步（以前只同步了 speakerOn，靠默认值凑巧对上）
        mediaSession?.micOn = micOn
        localCameraOn = true
        recording = false
        recordStartedAt = nil
        robotCharging = false
        robotNotice = nil
    }

    func hangup(quiet: Bool = false) {
        hangupSerial += 1
        cancelTimers()
        sendHangup()
        closeMedia()
        currentRoom = nil
        resetCallState()
        stage = .idle
        UIApplication.shared.isIdleTimerDisabled = false
        if phase != .idle && !phase.isFailed {
            phase = client == nil ? .idle : .authenticated
        }
        if !quiet {
            signalNote = "已挂断"
        }
    }

    /// The robot answered nothing and the twenty seconds ran out. Hang up so the
    /// robot's peer connection closes; otherwise the next call is treated as busy.
    private func finishNoAnswer() {
        log("20 秒没收到 receive_call_ready，按未接听处理", .error)
        hangup(quiet: true)
        callIssue = "机器人没有接听。视频电话可能要在机器人屏幕上点「接听」；看家请检查假云端和 MQTT。"
    }

    private func finishDrop() {
        log("连接中断 30 秒没恢复，挂断", .error)
        hangup(quiet: true)
        callIssue = "连接中断（30 秒没能恢复）。"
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

    // MARK: - Call timers

    /// T1: twenty seconds without `receive_call_ready` means the robot refused
    /// or never got the call. Nothing on the signalling channel reports that.
    private func armAnswerTimer() {
        answerTimer?.cancel()
        answerTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, !Task.isCancelled, self.stage == .dialing else { return }
            self.finishNoAnswer()
        }
    }

    /// T2: the robot said it is ready but no picture arrived.
    private func armMediaTimer() {
        mediaTimer?.cancel()
        mediaTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self, !Task.isCancelled, self.stage == .robotReady else { return }
            self.stage = .mediaTimeout
            self.callIssue = "已接听，但画面还没到。可能机器人没推视频，或 ICE 没通。"
            self.log("8 秒没等到画面", .error)
        }
    }

    /// T3: ICE dropped. The official app waits thirty seconds before giving up.
    private func startDropWatcher() {
        guard dropTimer == nil else { return }
        dropTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard let self, !Task.isCancelled, !self.iceConnected, self.stage != .idle else { return }
            self.finishDrop()
        }
    }

    private func cancelDropWatcher() {
        dropTimer?.cancel()
        dropTimer = nil
    }

    private func cancelTimers() {
        answerTimer?.cancel()
        answerTimer = nil
        mediaTimer?.cancel()
        mediaTimer = nil
        cancelDropWatcher()
    }

    private func handleIce(_ state: RTCIceConnectionState) {
        switch state {
        case .connected, .completed:
            iceConnected = true
            cancelDropWatcher()
            enterConnectedIfReady()
        case .disconnected, .failed:
            guard stage != .idle else { return }
            iceConnected = false
            startDropWatcher()
        case .new, .checking, .closed, .count:
            break
        @unknown default:
            break
        }
    }

    /// Connected needs both halves: ICE is up and the robot's picture arrived.
    /// `answer_signal` is deliberately not part of this — the fake cloud sends it
    /// on its own, so it proves nothing.
    private func enterConnectedIfReady() {
        guard iceConnected, remoteVideoTrack != nil else { return }
        guard stage == .dialing || stage == .robotReady || stage == .mediaTimeout else { return }
        cancelTimers()
        stage = .connected
        connectedAt = Date()
        callIssue = nil
        signalNote = "已接通。"
        log("ICE 已连通且收到画面，进入通话界面", .info)
    }

    func toggleFastMove() {
        fastMove.toggle()
    }

    /// Starts muted, like the official app. The speaker button opens the robot's
    /// voice, the mic button opens ours; the official screen has both.
    func toggleSpeaker() {
        speakerOn.toggle()
        mediaSession?.setSpeaker(speakerOn)
        log("扬声器 \(speakerOn ? "开" : "关")", .info)
    }

    func toggleMic() {
        micOn.toggle()
        mediaSession?.setMic(micOn)
        log("麦克风 \(micOn ? "开" : "关")", .info)
    }

    // MARK: - Extra commands the official home-camera screen has

    func speakOut(_ text: String) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        mediaSession?.sendCommand(DataChannelCommands.Speak.text(value))
        log("喊话：\(value)", .outbound)
    }

    func backToCharger() {
        mediaSession?.sendCommand(DataChannelCommands.plain(DataChannelCommands.Action.backToCharger))
        log("让机器人回充电座", .outbound)
    }

    func cancelBackToCharger() {
        mediaSession?.sendCommand(DataChannelCommands.plain(DataChannelCommands.Action.cancelBackToCharger))
        log("取消回充", .outbound)
    }

    /// Show a short-lived hint above the pad. Anything that used to only reach
    /// the log now also lands somewhere the user can actually see it.
    private var noticeDismissTask: Task<Void, Never>?

    private func flashNotice(_ text: String) {
        robotNotice = text
        noticeDismissTask?.cancel()
        noticeDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.robotNotice = nil
        }
    }

    func toggleRecord() {
        if recording {
            stopRecord(save: true)
        } else {
            mediaSession?.sendCommand(DataChannelCommands.plain(DataChannelCommands.Record.start))
            recording = true
            recordStartedAt = Date()
            log("开始录像（录在机器人本地）", .outbound)
            // The clip is written on the robot and only uploaded when recording
            // stops, so "where did it go" has to be answered at both ends.
            flashNotice("录制中 · 存在机器人本地，点停止才上传")
        }
    }

    func stopRecord(save: Bool) {
        guard recording else { return }
        let command = save ? DataChannelCommands.Record.stop : DataChannelCommands.Record.discard
        mediaSession?.sendCommand(DataChannelCommands.plain(command))
        recording = false
        recordStartedAt = nil
        log(save ? "停止录像并保存" : "停止录像且不保存", .outbound)
        if save {
            flashNotice("录像已保存 · 机器人上传完成后出现在「相册」")
        } else {
            flashNotice("录像已丢弃")
        }
    }

    func switchHomeCamera() {
        mediaSession?.sendCommand(DataChannelCommands.Camera.change(true))
        log("切换机器人摄像头（未验证）", .outbound)
    }

    func setLocalCamera(on: Bool) {
        localCameraOn = on
        mediaSession?.setLocalCamera(on: on)
        log("本机画面 \(on ? "开" : "关")", .outbound)
    }

    func switchLocalCamera() {
        mediaSession?.switchCamera()
        log("切换手机前后摄像头", .outbound)
    }

    /// The two pills in the official top bar re-dial with the other call type.
    /// The robot de-duplicates calls that arrive within two seconds of the last
    /// one, so the gap has to be longer than that.
    func switchCallStyle(to style: CallStyle) {
        guard settings.callStyle != style else { return }
        log("切换到\(style.title)，2.5 秒后重新拨号", .info)
        hangup(quiet: true)
        // If the user hangs up again while waiting, this serial moves on and the
        // pending re-dial gives up instead of calling out of nowhere.
        let serial = hangupSerial
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self, self.hangupSerial == serial, self.stage == .idle else { return }
            self.startCall(style: style)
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
            autoReconnectUsed = false   // 连上了，下次掉线还允许自动重试一次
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
            if stage == .dialing {
                answerTimer?.cancel()
                answerTimer = nil
                stage = .robotReady
                armMediaTimer()
            }
            signalNote = "机器人已就绪，正在建流。"
            ensureMediaSession()
            mediaSession?.startOfferIfNeeded()
        case "answer_signal":
            guard currentRoom != nil else { return }
            phase = .answered
            // The fake cloud sends this 1.2 s after receive_call, so it says
            // nothing about whether anyone picked up.
            signalNote = "收到 answer_signal（假云端代发，不作接通依据）"
        case "answer_client_ready":
            signalNote = "收到 answer_client_ready，开始建流。"
            ensureMediaSession()
            mediaSession?.startOfferIfNeeded()
        case "hangup":
            cancelTimers()
            closeMedia()
            currentRoom = nil
            resetCallState()
            stage = .idle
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
        cancelTimers()
        closeMedia()
        client?.close()
        client = nil
        currentRoom = nil
        resetCallState()
        stage = .idle
        UIApplication.shared.isIdleTimerDisabled = false
        phase = .failed(message)
        signalNote = message
        log(message, .error)
        // 【2026-12-10】掉线后自动重连一次：以前必须手动杀掉 App 再进，
        // 因为半开链路既不触发 onDisconnect、也没有心跳超时判断。
        scheduleAutoReconnect()
    }

    /// 每条"掉线"只自动重试一次；成功了才重置额度，失败就交给用户点重连。
    private var autoReconnectUsed = false

    private func scheduleAutoReconnect() {
        guard !autoReconnectUsed else { return }
        // 通话中不自动重连：会打断用户。
        guard stage == .idle else { return }
        autoReconnectUsed = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard self.phase.isFailedOrIdle else { return }
            self.log("掉线后自动重连（一次）", .info)
            self.toggleConnection()
        }
    }

    private func ensureMediaSession() {
        guard mediaSession == nil else { return }
        let session = HomecamMediaSession(
            strategy: MediaStrategy.at(settings.strategy),
            useStun: settings.useStun
        )
        // 【2026-12-10】新建的会话默认"有声音"，这里先按当前页面意图同步一次。
        // 否则首次进看家时：界面图标是静音，实际远端音轨却是 enabled，能听到声音。
        session.speakerOn = speakerOn
        // 【2026-12-15】麦克风也同步（以前没同步，靠 closeMedia 重建对象后的默认 false 凑巧对上）
        session.micOn = micOn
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
                    self?.enterConnectedIfReady()
                }
            }
        }
        // Only a video call sends the phone camera. The official home-camera
        // flow never does (`avatar/b.java:41` pairs `enable_video=false` with
        // `enable_home_camera=true`); home-camera is one-way by design.
        session.sendLocalVideo = settings.callStyle == .videoCall
        session.onLocalVideoTrack = { [weak self] track in
            Task { @MainActor in
                self?.localVideoTrack = track
            }
        }
        session.onIceState = { [weak self] state in
            Task { @MainActor in
                self?.handleIce(state)
            }
        }
        session.onFailure = { [weak self] message in
            Task { @MainActor in
                guard let self else { return }
                self.log(message, .error)
                self.hangup(quiet: true)
                self.callIssue = message
            }
        }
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
        localVideoTrack = nil
        dataChannelReady = false
        recording = false
        recordStartedAt = nil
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
