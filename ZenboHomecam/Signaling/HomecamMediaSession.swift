import Foundation
import WebRTC

/// Caller-side media for the official homecam session.
///
/// The fake cloud only forwards `send_msg` to the other peer as `send_msg_client`.
/// This phone stays the offerer. The offer uses Plan B (`sdpSemantics = .planB`)
/// plus a local stream id `ARDAMS`, so the SDP groups `audio video data` with
/// audio before video. It does not talk to port 8765.
///
/// Signaling JSON is a string. `sdp` is written before `type`. Candidates use
/// `id`/`label` with mid names `audio`, `video`, or `data`. Head and walk lines
/// go out on the DataChannel labeled `sdk_user`, not Socket.IO.
/// Receive-side numbers for the video track, refreshed every two seconds.
struct VideoStats: Equatable {
    var kbps = 0
    var fps = 0
    var width = 0
    var height = 0
    var lost = 0
    var rttMs = 0
    var jitterMs = 0
    var ready = false

    var summary: String {
        guard ready else { return "统计中…" }
        return "\(kbps)kbps · \(fps)fps · \(width)×\(height) · 丢\(lost) · RTT \(rttMs)ms"
    }
}

final class HomecamMediaSession: NSObject {
    var onSend: ((String) -> Void)?
    var onLog: ((String) -> Void)?
    var onVideoTrack: ((RTCVideoTrack?) -> Void)?
    var onDataChannelOpen: ((Bool) -> Void)?
    /// Status strings the robot pushes over the data channel, e.g.
    /// `status_battery_charging`, `STATUS_NO_CHARGE`,
    /// `obstacle_warning_for_control`.
    var onStatus: ((String) -> Void)?
    /// Live receive-side numbers, so a laggy picture can be explained instead of
    /// guessed at.
    var onStats: ((VideoStats) -> Void)?
    /// ICE state is the only trustworthy "we are really connected" signal,
    /// because the fake cloud sends `answer_signal` on its own.
    var onIceState: ((RTCIceConnectionState) -> Void)?
    /// Fatal trouble: the robot hung up over the data channel, or ICE failed.
    var onFailure: ((String) -> Void)?
    /// The local camera track, so the video-call screen can show a preview.
    var onLocalVideoTrack: ((RTCVideoTrack?) -> Void)?

    private let strategy: MediaStrategy
    private let useStun: Bool

    init(strategy: MediaStrategy, useStun: Bool) {
        self.strategy = strategy
        self.useStun = useStun
        super.init()
    }

    private var factory: RTCPeerConnectionFactory?
    private var peerConnection: RTCPeerConnection?
    private var localChannel: RTCDataChannel?
    private var remoteChannel: RTCDataChannel?
    private var videoTrack: RTCVideoTrack?
    private var remoteAudioTrack: RTCAudioTrack?
    private var localAudioTrack: RTCAudioTrack?
    private var localStream: RTCMediaStream?
    private var localCapturer: RTCCameraVideoCapturer?
    private var localVideoTrack: RTCVideoTrack?
    private var localVideoSource: RTCVideoSource?
    private var capturePosition: AVCaptureDevice.Position = .front
    private var captureRunning = false
    private var started = false
    private var localOfferSet = false
    private var hasRemoteDescription = false
    private var answerArrived = false
    /// True once we answered the robot's own offer. The robot sends an offer a
    /// few milliseconds after `receive_call`, so in practice the phone ends up
    /// being the answerer, not the offerer.
    private var answeringRemoteOffer = false
    private var role = "主叫"
    private var pendingSignals: [String] = []
    private var pendingCandidates: [RTCIceCandidate] = []
    private var queuedAnswerSDP: String?
    private var lastOfferSDP = ""
    private var midByIndex: [Int32: String] = [:]
    private let stunURL = "stun:stun.l.google.com:19302"
    /// 数据通道名。看家用 `sdk_user`，官方建图用 `SLAM user`（大小写和空格都不能改）。
    private var dataChannelLabel = "sdk_user"
    /// 【2026-12-11 20:55】建图模式。
    ///
    /// 官方建图里**机器人是 offerer**：客户端连上 9256 后什么都不发，等机器人发 offer
    /// 再 answer，answer 之后紧跟一条 `{"type":"cusid","id":...}`。
    /// 所以建图时必须 ① 不发本地 offer ② answer 后补 cusid ③ 通道名换成 SLAM user。
    var isSlamMode = false
    /// 建图时用来发 cusid 的值，必须和机器人启动时 `checked_cusId` 一致。
    var slamCusid: String?
    /// WebRTC SSL must be initialised once per process, not once per session.
    private static let sslReady: Bool = {
        _ = RTCInitializeSSL()
        return true
    }()

    func startOfferIfNeeded() {
        onMain { [weak self] in
            guard let self, !self.started else { return }
            self.started = true
            self.openPeerConnection()
            self.drainSignals()
        }
    }

    /// 【2026-12-11 20:57】以"建图客户端"身份启动：不发本地 offer，只建连接等机器人发。
    ///
    /// 这套角色和看家相反：看家是手机发 offer、机器人 answer；建图是机器人发 offer、
    /// 手机 answer 并紧跟 cusid。官方 `DirectControlFragment` 就是这么走的。
    func startAsSlamClient(cusid: String) {
        isSlamMode = true
        slamCusid = cusid
        dataChannelLabel = "SLAM user"
        onLog?("建图模式：通道= SLAM user，等机器人发 offer（cusid=\(cusid)）")
        startOfferIfNeeded()
    }

    func receive(_ text: String) {
        onMain { [weak self] in
            guard let self else { return }
            self.pendingSignals.append(text)
            self.drainSignals()
        }
    }

    func sendCommand(_ text: String) {
        onMain { [weak self] in
            self?.sendData(text)
        }
    }

    func close() {
        onMain { [weak self] in
            guard let self else { return }
            self.started = false
            self.localOfferSet = false
            self.answerArrived = false
            self.answeringRemoteOffer = false
            self.role = "主叫"
            self.queuedAnswerSDP = nil
            self.lastOfferSDP = ""
            self.midByIndex.removeAll()
            self.localStream = nil
            self.videoTrack = nil
            self.remoteAudioTrack = nil
            self.speakerOn = false
            self.micOn = false
            self.stopStats()
            self.localCapturer?.stopCapture()
            self.localCapturer = nil
            self.captureRunning = false
            self.localVideoTrack = nil
            self.localVideoSource = nil
            self.onLocalVideoTrack?(nil)
            self.localChannel?.delegate = nil
            self.remoteChannel?.delegate = nil
            self.localChannel?.close()
            self.remoteChannel?.close()
            self.localChannel = nil
            self.remoteChannel = nil
            self.peerConnection?.close()
            self.peerConnection = nil
            self.factory = nil
            self.hasRemoteDescription = false
            self.pendingCandidates.removeAll()
            self.pendingSignals.removeAll()
        }
    }

    private func openPeerConnection() {
        _ = Self.sslReady
        let encoder = RTCDefaultVideoEncoderFactory()
        let decoder = RTCDefaultVideoDecoderFactory()
        let factory = RTCPeerConnectionFactory(encoderFactory: encoder, decoderFactory: decoder)
        self.factory = factory

        let config = RTCConfiguration()
        // Deprecated in M137, but the robot's native stack is Plan B and only
        // answers an offer whose mids are audio/video/data.
        config.sdpSemantics = .planB
        config.rtcpMuxPolicy = .require
        config.bundlePolicy = .maxBundle
        config.continualGatheringPolicy = .gatherContinually
        config.iceServers = useStun ? [RTCIceServer(urlStrings: [stunURL])] : []

        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            onLog?("建不起 RTCPeerConnection")
            started = false
            return
        }
        peerConnection = pc
        startStats(pc)

        // 【2026-12-11】只有确实要发音视频时才建流。
        // 建图模式下音视频全关，若还 `pc.add(stream)`，即使 stream 为空，
        // SDP 也可能多出 audio/video 段，和机器人 offer 对不齐 → 协商失败。
        if strategy.includeAudio || strategy.includeVideo {
            let stream = factory.mediaStream(withStreamId: "ARDAMS")
            if strategy.includeAudio {
                let audioSource = factory.audioSource(with: nil)
                let audioTrack = factory.audioTrack(with: audioSource, trackId: "ARDAMSa0")
                audioTrack.isEnabled = micOn
                localAudioTrack = audioTrack
                stream.addAudioTrack(audioTrack)
            }
            if strategy.includeVideo {
                let videoSource = factory.videoSource()
                let localVideo = factory.videoTrack(with: videoSource, trackId: "ARDAMSv0")
                stream.addVideoTrack(localVideo)
                localVideoTrack = localVideo
                localVideoSource = videoSource
                onLocalVideoTrack?(localVideo)
                if sendLocalVideo {
                    startSendingCamera(source: videoSource)
                }
            }
            pc.add(stream)
            localStream = stream
        } else {
            onLog?("纯通道模式：不建媒体流，只等机器人的数据段")
        }
        onLog?("策略 \(strategy.title)：音频 \(strategy.includeAudio ? "开" : "关")，视频 \(strategy.includeVideo ? "开" : "关")，数据段 \(strategy.legacyData ? "老写法" : "新写法")")

        let audioSession = RTCAudioSession.sharedInstance()
        audioSession.useManualAudio = false
        audioSession.isAudioEnabled = true

        // The official app is always the caller and offers right away; the robot
        // waits for that offer and answers. Keep a short wait so a robot that
        // offers first can still be answered.
        DispatchQueue.main.asyncAfter(deadline: .now() + strategy.offerDelay) { [weak self] in
            guard let self, self.peerConnection === pc, !self.answeringRemoteOffer, !self.isSlamMode else { return }
            self.onLog?("本机发起（等待 \(String(format: "%.2f", self.strategy.offerDelay)) 秒后）")
            self.createAndSendOffer(pc)
        }
    }

    private func createAndSendOffer(_ pc: RTCPeerConnection) {
        // Only the offerer may create the channel. When the robot offers, it
        // brings its own `sdk_user` channel and we adopt it in didOpen.
        if strategy.includeData {
            let channelConfig = RTCDataChannelConfiguration()
            channelConfig.isOrdered = true
            channelConfig.channelId = 1
            if let channel = pc.dataChannel(forLabel: dataChannelLabel, configuration: channelConfig) {
                channel.delegate = self
                localChannel = channel
                onLog?("已创建数据通道 \(dataChannelLabel) id=1")
            }
        } else {
            onLog?("本次策略不带数据通道")
        }
        let offerConstraints = RTCMediaConstraints(
            mandatoryConstraints: [
                "OfferToReceiveAudio": "true",
                "OfferToReceiveVideo": "true",
            ],
            optionalConstraints: nil
        )
        pc.offer(for: offerConstraints) { [weak self] sdp, error in
            self?.onMain {
                guard let self else { return }
                if self.answeringRemoteOffer {
                    self.onLog?("已在回答机器人请求，放弃本地 offer")
                    return
                }
                if let error {
                    self.onLog?("创建 offer 失败：\(error.localizedDescription)")
                    return
                }
                guard let sdp else {
                    self.onLog?("创建 offer 没有 SDP")
                    return
                }
                let aligned = PlanBOfferAligner.align(sdp.sdp, legacyData: self.strategy.legacyData)
                if aligned.changed {
                    self.onLog?("Plan B offer 已改写成 BUNDLE audio video data")
                } else {
                    self.onLog?("Plan B offer 已是 audio/video/data 分组")
                }
                self.installLocalOffer(aligned.sdp, fallback: sdp.sdp)
            }
        }
    }

    /// We are the answerer: the robot offered, so answer it.
    private func answerRemoteOffer(_ sdp: String) {
        guard let pc = peerConnection else { return }
        answeringRemoteOffer = true
        role = "接听方"
        lastOfferSDP = sdp
        indexMids(sdp)
        let remote = RTCSessionDescription(type: .offer, sdp: sdp)
        pc.setRemoteDescription(remote) { [weak self] error in
            self?.onMain {
                guard let self else { return }
                if let error {
                    self.onLog?("设置机器人 offer 失败：\(error.localizedDescription)")
                    self.answeringRemoteOffer = false
                    self.role = "主叫"
                    return
                }
                self.hasRemoteDescription = true
                self.onLog?("已设置机器人 offer，准备回答")
                self.onLog?("机器人提议：\(PlanBOfferAligner.videoCodecSummary(sdp))")
                self.flushCandidates()
                let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
                pc.answer(for: constraints) { [weak self] answer, error in
                    self?.onMain {
                        guard let self else { return }
                        if let error {
                            self.onLog?("创建 answer 失败：\(error.localizedDescription)")
                            return
                        }
                        guard let answer else {
                            self.onLog?("创建 answer 没有 SDP")
                            return
                        }
                        self.installLocalAnswer(answer, on: pc)
                    }
                }
            }
        }
    }

    private func installLocalAnswer(_ answer: RTCSessionDescription, on pc: RTCPeerConnection) {
        pc.setLocalDescription(answer) { [weak self] error in
            self?.onMain {
                guard let self else { return }
                if let error {
                    self.onLog?("设置本地 answer 失败：\(error.localizedDescription)")
                    return
                }
                self.answerArrived = true
                // 【2026-12-14】双保险：和看家那条路保持一致，先把 CRLF 拍平成 LF 再序列化。
                // 机器人自己发 offer 用的是 CRLF，但它解析 LF 没问题（看家的 offer 一直是 LF，实测通过）。
                let wireSdp = answer.sdp
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                let json = SignalingJSON.object([
                    ("sdp", .string(wireSdp)),
                    ("type", .string("answer")),
                ])
                self.onSend?(json)
                self.onLog?("已发送 answer")
                if !SignalingJSON.isValid(json) {
                    self.onLog?("⚠️ answer 的 JSON 自检不通过（可能有裸换行），机器人会解析失败")
                }
                // 【2026-12-11 20:57】建图：answer 之后必须**紧跟** cusid，顺序不能反。
                // 机器人收到后做 equals(mCusID)，不等就发 CUSIDNOT → 取消建图 → 删子图库 → 挂断。
                if let cusid = self.slamCusid, !cusid.isEmpty {
                    self.onSend?("{\"id\":\"\(cusid)\",\"type\":\"cusid\"}")
                    self.onLog?("已发送 cusid \(cusid)")
                }
                self.onLog?("完整 answer 出站 \(json)")
                self.logSummary()
            }
        }
    }

    private func drainSignals() {
        guard peerConnection != nil else { return }
        let batch = pendingSignals
        pendingSignals.removeAll()
        for text in batch {
            apply(text)
        }
    }

    private func apply(_ text: String) {
        guard let signal = RtcInbound.parse(text) else {
            // Log the whole frame: the robot writes raw newlines inside its SDP
            // string, and a truncated frame is useless for diagnosis.
            onLog?("无法解析信令 \(text)")
            return
        }
        if signal.sdp != nil || signal.candidate != nil {
            onLog?("完整入站 \(text)")
        }
        switch signal.type {
        case "answer", "pranswer":
            guard let sdp = signal.sdp else {
                onLog?("answer 没有 sdp")
                return
            }
            if answeringRemoteOffer {
                onLog?("本机是接听方，忽略对端 answer")
                return
            }
            if !localOfferSet {
                queuedAnswerSDP = sdp
                onLog?("answer 先到，等本地 offer 设置完再应用")
                return
            }
            applyRemoteAnswer(sdp)
        case "offer":
            guard let sdp = signal.sdp, !sdp.isEmpty else {
                onLog?("对端 offer 没有 sdp")
                return
            }
            if answeringRemoteOffer {
                onLog?("已经回答过对端 offer，忽略重复 offer")
                return
            }
            if localOfferSet {
                onLog?("已发过本地 offer，忽略对端 offer（避免双方同时发）")
                return
            }
            answerRemoteOffer(sdp)
        case "candidate":
            guard let raw = signal.candidate, !raw.isEmpty else { return }
            let mid = signal.sdpMid ?? "0"
            let index = signal.sdpMLineIndex ?? 0
            let ice = RTCIceCandidate(sdp: raw, sdpMLineIndex: index, sdpMid: mid)
            if hasRemoteDescription {
                add(ice)
            } else {
                pendingCandidates.append(ice)
            }
        case "video_media_status":
            onLog?("机器人视频 \(signal.enable == false ? "关闭" : "开启")")
        case "audio_media_status":
            onLog?("机器人音频 \(signal.enable == false ? "关闭" : "开启")")
        default:
            onLog?("信令 \(signal.type)")
        }
    }

    private func flushCandidates() {
        let queued = pendingCandidates
        pendingCandidates.removeAll()
        for candidate in queued {
            add(candidate)
        }
    }

    private func add(_ candidate: RTCIceCandidate) {
        peerConnection?.add(candidate) { [weak self] error in
            if let error {
                self?.onMain {
                    self?.onLog?("添加 candidate 失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func installLocalOffer(_ preferred: String, fallback: String) {
        setLocalOffer(preferred) { [weak self] error in
            guard let self else { return }
            if error != nil, preferred != fallback {
                self.onLog?("改写后的 offer 未被接受，改用原生 SDP：\(error?.localizedDescription ?? "")")
                self.setLocalOffer(fallback) { [weak self] fallbackError in
                    guard let self else { return }
                    if let fallbackError {
                        self.onLog?("设置本地 offer 失败：\(fallbackError.localizedDescription)")
                        return
                    }
                    self.finishLocalOffer(fallback)
                }
                return
            }
            if let error {
                self.onLog?("设置本地 offer 失败：\(error.localizedDescription)")
                return
            }
            self.finishLocalOffer(preferred)
        }
    }

    private func setLocalOffer(_ sdp: String, done: @escaping (Error?) -> Void) {
        let description = RTCSessionDescription(type: .offer, sdp: sdp)
        peerConnection?.setLocalDescription(description) { [weak self] error in
            self?.onMain {
                done(error)
            }
        }
    }

    private func finishLocalOffer(_ sdp: String) {
        localOfferSet = true
        lastOfferSDP = sdp
        indexMids(sdp)
        let json = SignalingJSON.object([
            ("sdp", .string(sdp)),
            ("type", .string("offer")),
        ])
        onSend?(json)
        onLog?("完整 offer \(json)")
        if !SignalingJSON.isValid(json) {
            onLog?("⚠️ offer 的 JSON 自检不通过（可能有裸换行）")
        }
        emitOrdered([
            ("type", .string("video_media_status")),
            ("enable", .bool(true)),
        ])
        // 【2026-12-15】这条说的是「本地(手机)麦克风」状态，所以用 micOn，不是 speakerOn。
        // 官方初始本地麦是关的（HomeCameraCallerControlFragment:1358 ae=false）。
        emitOrdered([
            ("type", .string("audio_media_status")),
            ("enable", .bool(micOn)),
        ])
        onLog?("已发送 offer")
        logSummary()
        if let queued = queuedAnswerSDP {
            queuedAnswerSDP = nil
            applyRemoteAnswer(queued)
        }
    }

    private func applyRemoteAnswer(_ sdp: String) {
        let description = RTCSessionDescription(type: .answer, sdp: sdp)
        peerConnection?.setRemoteDescription(description) { [weak self] error in
            self?.onMain {
                guard let self else { return }
                if let error {
                    self.onLog?("设置 answer 失败：\(error.localizedDescription)")
                    return
                }
                self.answerArrived = true
                self.hasRemoteDescription = true
                self.flushCandidates()
                self.onLog?("已设置 answer")
                self.onLog?("协商结果：\(PlanBOfferAligner.videoCodecSummary(sdp))")
                self.onLog?("完整 answer \(SignalingJSON.object([("sdp", .string(sdp)), ("type", .string("answer"))]))")
                self.logSummary()
            }
        }
    }

    private func emit(_ object: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            onLog?("无法编码信令")
            return
        }
        onSend?(text)
    }

    private func emitOrdered(_ fields: [(String, SignalingJSON.Scalar)]) {
        onSend?(SignalingJSON.object(fields))
    }

    private func midName(for candidate: RTCIceCandidate) -> String {
        if let mid = candidate.sdpMid, mid == "audio" || mid == "video" || mid == "data" {
            return mid
        }
        if let mapped = midByIndex[candidate.sdpMLineIndex] {
            return mapped
        }
        switch candidate.sdpMLineIndex {
        case 0: return "audio"
        case 1: return "video"
        case 2: return "data"
        default: return candidate.sdpMid ?? "audio"
        }
    }

    private func indexMids(_ sdp: String) {
        midByIndex.removeAll()
        var index: Int32 = -1
        var waitingForMid = false
        for line in sdp.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n") {
            if line.hasPrefix("m=") {
                index += 1
                waitingForMid = true
            } else if waitingForMid, line.hasPrefix("a=mid:") {
                midByIndex[index] = String(line.dropFirst("a=mid:".count))
                waitingForMid = false
            }
        }
    }

    private func logSummary() {
        let bundle = PlanBOfferAligner.bundleNames(lastOfferSDP).joined(separator: " ")
        let lines = PlanBOfferAligner.mLineOrder(lastOfferSDP).joined(separator: ",")
        let state = localChannel.map { Self.channelStateName($0.readyState) } ?? "none"
        onLog?("摘要 \(role) BUNDLE=\(bundle.isEmpty ? "?" : bundle) m行=\(lines.isEmpty ? "?" : lines) answer=\(answerArrived ? "已到" : "未到") DC=\(dataChannelLabel)/\(state)")
    }

    private static func channelStateName(_ state: RTCDataChannelState) -> String {
        switch state {
        case .connecting: return "connecting"
        case .open: return "open"
        case .closing: return "closing"
        case .closed: return "closed"
        @unknown default: return "unknown"
        }
    }

    private func sendData(_ text: String, logSend: Bool = true) {
        let channel = [localChannel, remoteChannel].compactMap { $0 }.first { $0.readyState == .open }
        guard let channel else {
            if logSend {
                onLog?("数据通道还没开，未发送 \(text.prefix(40))")
            }
            return
        }
        let buffer = RTCDataBuffer(data: Data(text.utf8), isBinary: false)
        if channel.sendData(buffer) {
            if logSend {
                onLog?("DC \(text.prefix(80))")
            }
        } else if logSend {
            onLog?("数据通道发送失败")
        }
    }

    private func adopt(_ channel: RTCDataChannel) {
        if channel === localChannel {
            publishChannelState()
            return
        }
        if remoteChannel !== channel {
            remoteChannel?.delegate = nil
            remoteChannel = channel
            channel.delegate = self
        }
        publishChannelState()
    }

    private func publishChannelState() {
        let open = [localChannel, remoteChannel].compactMap { $0 }.contains { $0.readyState == .open }
        onDataChannelOpen?(open)
    }

    /// Turn on the phone camera and feed it into the same video track, so the
    /// robot's callee screen has something to render on its end.
    private func startSendingCamera(source: RTCVideoSource) {
        if let capturer = localCapturer {
            if !captureRunning {
                startCapture(capturer: capturer, device: nil)
            }
            return
        }
        let capturer = RTCCameraVideoCapturer(delegate: source)
        localCapturer = capturer
        startCapture(capturer: capturer, device: nil)
    }

    func setLocalCamera(on: Bool) {
        onMain { [weak self] in
            guard let self else { return }
            if on {
                guard let source = self.localVideoSource else {
                    self.onLog?("双向视频：没有本地视频轨，开不了摄像头")
                    return
                }
                self.startSendingCamera(source: source)
            } else {
                self.localCapturer?.stopCapture()
                self.captureRunning = false
                self.onLog?("双向视频：已关掉手机摄像头")
            }
        }
    }

    /// Front and back are separate devices, so the capture has to stop before
    /// the new one starts.
    func switchCamera() {
        onMain { [weak self] in
            guard let self, let capturer = self.localCapturer, self.captureRunning else {
                self?.onLog?("双向视频：摄像头没开，先开再切")
                return
            }
            let devices = RTCCameraVideoCapturer.captureDevices()
            let want: AVCaptureDevice.Position = self.capturePosition == .front ? .back : .front
            guard let device = devices.first(where: { $0.position == want })
                    ?? devices.first(where: { $0.position != self.capturePosition }) else {
                self.onLog?("双向视频：没有另一个摄像头")
                return
            }
            capturer.stopCapture()
            self.startCapture(capturer: capturer, device: device)
        }
    }

    private func startCapture(capturer: RTCCameraVideoCapturer, device wanted: AVCaptureDevice?) {
        let devices = RTCCameraVideoCapturer.captureDevices()
        guard let device = wanted
            ?? devices.first(where: { $0.position == capturePosition })
            ?? devices.first else {
            onLog?("双向视频：没找到摄像头")
            return
        }
        let formats = RTCCameraVideoCapturer.supportedFormats(for: device)
        let targetArea: Int32 = 640 * 480
        let format = formats.min { a, b in
            let da = abs(size(of: a).width * size(of: a).height - targetArea)
            let db = abs(size(of: b).width * size(of: b).height - targetArea)
            return da < db
        }
        guard let format else {
            onLog?("双向视频：摄像头没有可用格式")
            return
        }
        let maxRate = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30
        let fps = min(30, max(15, Int(maxRate)))
        capturePosition = device.position
        captureRunning = true
        capturer.startCapture(with: device, format: format, fps: fps) { [weak self] error in
            if let error {
                self?.onMain { self?.onLog?("双向视频启动失败：\(error.localizedDescription)") }
            }
        }
        let chosen = size(of: format)
        let which = device.position == .front ? "前" : "后"
        onLog?("双向视频：手机\(which)摄 \(chosen.width)×\(chosen.height) @\(fps)fps")
    }

    private func size(of format: AVCaptureDevice.Format) -> CMVideoDimensions {
        CMVideoFormatDescriptionGetDimensions(format.formatDescription)
    }

    private func attach(video track: RTCVideoTrack?) {
        guard videoTrack !== track else { return }
        videoTrack = track
        onVideoTrack?(track)
        if track != nil {
            onLog?("已接到机器人视频轨")
        }
    }

    /// 扬声器：只控制**本机**要不要播放机器人的声音（下行）。
    ///
    /// 官方 `setRemoteAudioEnable(z)` 也只改本地远端音轨、**不发任何消息**。
    /// 【2026-12-15】以前这里多发了一条 `audio_media_status` —— 那条消息的语义是
    /// 「本地(手机)麦克风」的状态，不是「我愿不愿意听」；机器人端看家链路也从不读它。
    func setSpeaker(_ on: Bool) {
        onMain { [weak self] in
            guard let self else { return }
            self.speakerOn = on
            self.remoteAudioTrack?.isEnabled = on
            let actual = self.remoteAudioTrack.map { $0.isEnabled ? "true" : "false" } ?? "nil(尚未收到机器人音轨)"
            self.onLog?("扬声器 \(on ? "开" : "关")：本机远端轨 enabled=\(actual)，不发消息")
        }
    }

    /// 麦克风：上行（手机 → 机器人）。
    ///
    /// 【2026-12-15】与官方 `setLocalAudioEnable(z)` 对齐：改本地音轨 enable，
    /// **并**发 `audio_media_status{enable}` 告知机器人。
    /// 附一行诊断（本地轨真实状态）——上次「关麦还能听到」无法从代码判断，
    /// 装这版后日志里直接能看到 enabled 是真是假。
    func setMic(_ on: Bool) {
        onMain { [weak self] in
            guard let self else { return }
            self.micOn = on
            self.localAudioTrack?.isEnabled = on
            let actual = self.localAudioTrack.map { $0.isEnabled ? "true" : "false" } ?? "nil(无本地音轨)"
            self.emitOrdered([
                ("type", .string("audio_media_status")),
                ("enable", .bool(on)),
            ])
            self.onLog?("麦克风 \(on ? "开" : "关")：本地轨 enabled=\(actual)，已发 audio_media_status=\(on)")
        }
    }

    private func attach(audio track: RTCAudioTrack?) {
        remoteAudioTrack = track
        track?.isEnabled = speakerOn
    }

    var speakerOn = true
    var micOn = false
    /// Send the phone camera to the robot.
    var sendLocalVideo = false

    private var statsTimer: Timer?
    private var lastBytes: Int64 = 0
    private var lastStatsAt: TimeInterval = 0
    private var statsLogged = false

    private func startStats(_ pc: RTCPeerConnection) {
        stopStats()
        lastBytes = 0
        lastStatsAt = Date().timeIntervalSince1970
        statsTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            pc.statistics { report in
                self.handle(report)
            }
        }
    }

    private func stopStats() {
        statsTimer?.invalidate()
        statsTimer = nil
    }

    private func handle(_ report: RTCStatisticsReport) {
        var stats = VideoStats()
        var bytes: Int64 = 0
        var matched = false
        if !statsLogged {
            statsLogged = true
            var sample: [String] = []
            for item in report.statistics.values.prefix(14) {
                let media = (item.values["kind"] as? String)
                    ?? (item.values["mediaType"] as? String)
                    ?? (item.values["media_type"] as? String)
                    ?? "-"
                sample.append("\(item.type)/\(media)")
            }
            onLog?("统计条目：\(sample.joined(separator: " "))")
        }
        for item in report.statistics.values {
            let values = item.values
            guard item.type == "inbound-rtp" else { continue }
            let media = (values["kind"] as? String)
                ?? (values["mediaType"] as? String)
                ?? (values["media_type"] as? String)
                ?? ""
            guard media.lowercased() == "video" || media.isEmpty else { continue }
            matched = true
            bytes = (values["bytesReceived"] as? NSNumber)?.int64Value ?? bytes
            stats.fps = (values["framesPerSecond"] as? NSNumber)?.intValue ?? stats.fps
            stats.lost = (values["packetsLost"] as? NSNumber)?.intValue ?? stats.lost
            stats.width = (values["frameWidth"] as? NSNumber)?.intValue ?? stats.width
            stats.height = (values["frameHeight"] as? NSNumber)?.intValue ?? stats.height
            let jitter = (values["jitter"] as? NSNumber)?.doubleValue ?? 0
            if jitter > 0 { stats.jitterMs = Int(jitter * 1000) }
        }
        for item in report.statistics.values {
            let values = item.values
            guard item.type == "candidate-pair" else { continue }
            let isSucceeded = (values["state"] as? String) == "succeeded"
                || (values["selected"] as? NSNumber)?.boolValue == true
            guard isSucceeded else { continue }
            let rtt = (values["currentRoundTripTime"] as? NSNumber)?.doubleValue ?? 0
            if rtt > 0 { stats.rttMs = Int(rtt * 1000) }
        }
        let now = Date().timeIntervalSince1970
        if lastBytes > 0, now > lastStatsAt {
            let bits = Double(bytes - lastBytes) * 8
            stats.kbps = max(0, Int(bits / (now - lastStatsAt) / 1000))
        }
        lastBytes = bytes
        lastStatsAt = now
        // Only publish once we actually found the video section; otherwise the
        // panel sits at zeros and looks like a broken stream.
        guard matched else { return }
        stats.ready = true
        onMain { [weak self] in self?.onStats?(stats) }
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }
}

extension HomecamMediaSession: RTCPeerConnectionDelegate {
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {
        onMain { [weak self] in
            self?.attach(audio: stream.audioTracks.first)
            self?.attach(video: stream.videoTracks.first)
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {
        onMain { [weak self] in
            guard let self, let track = stream.videoTracks.first, track === self.videoTrack else { return }
            self.attach(video: nil)
        }
    }

    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        onMain { [weak self] in
            self?.onLog?("ICE \(Self.iceName(newState))")
            self?.onIceState?(newState)
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        onMain { [weak self] in
            guard let self else { return }
            let mid = self.midName(for: candidate)
            let index = Int(candidate.sdpMLineIndex)
            self.emitOrdered([
                ("id", .string(mid)),
                ("label", .int(index)),
                ("candidate", .string(candidate.sdp)),
                ("sdpMid", .string(mid)),
                ("sdpMLineIndex", .int(index)),
                ("type", .string("candidate")),
            ])
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        onMain { [weak self] in
            self?.adopt(dataChannel)
            self?.onLog?("对端打开数据通道 \(dataChannel.label)")
        }
    }

    func peerConnection(
        _ peerConnection: RTCPeerConnection,
        didAdd rtpReceiver: RTCRtpReceiver,
        streams: [RTCMediaStream]
    ) {
        onMain { [weak self] in
            if let track = rtpReceiver.track as? RTCVideoTrack {
                self?.attach(video: track)
            } else if let track = rtpReceiver.track as? RTCAudioTrack {
                self?.attach(audio: track)
            } else if let track = streams.first?.videoTracks.first {
                self?.attach(video: track)
            }
        }
    }

    private static func iceName(_ state: RTCIceConnectionState) -> String {
        switch state {
        case .new: return "new"
        case .checking: return "checking"
        case .connected: return "connected"
        case .completed: return "completed"
        case .failed: return "failed"
        case .disconnected: return "disconnected"
        case .closed: return "closed"
        case .count: return "count"
        @unknown default: return "unknown"
        }
    }
}

extension HomecamMediaSession: RTCDataChannelDelegate {
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        onMain { [weak self] in
            self?.adopt(dataChannel)
            if dataChannel.readyState == .open {
                self?.onLog?("数据通道已开 \(dataChannel.label)")
            }
            self?.logSummary()
        }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary, let text = String(data: buffer.data, encoding: .utf8) else { return }
        onMain { [weak self] in
            guard let self else { return }
            if text.contains(DataChannelCommands.Heartbeat.fromRobot) {
                self.sendData(DataChannelCommands.Heartbeat.response, logSend: false)
            } else if text.contains(DataChannelCommands.Sdk.hangup) {
                self.onLog?("DC ← 机器人要求挂断")
                self.onFailure?("机器人挂断了通话")
            } else {
                self.onLog?("DC ← \(text.prefix(80))")
                self.onStatus?(text)
            }
        }
    }
}

private struct RtcInbound {
    var type: String
    var sdp: String?
    var candidate: String?
    var sdpMid: String?
    var sdpMLineIndex: Int32?
    var enable: Bool?

    static func parse(_ text: String) -> RtcInbound? {
        guard let object = decodeObject(text) else { return nil }
        var sdp = object["sdp"] as? String
        if sdp == nil, let payload = object["payload"] as? [String: Any] {
            sdp = payload["sdp"] as? String
        }
        if sdp == nil, let nested = object["sdp"] as? [String: Any] {
            sdp = nested["sdp"] as? String
        }
        let candidate = object["candidate"] as? String
        let type = inferredType(object["type"] as? String, sdp: sdp, candidate: candidate)
        guard let type else { return nil }
        return RtcInbound(
            type: type,
            sdp: sdp,
            candidate: candidate,
            sdpMid: (object["sdpMid"] as? String) ?? (object["id"] as? String),
            sdpMLineIndex: int32(object["sdpMLineIndex"]) ?? int32(object["label"]),
            enable: object["enable"] as? Bool
        )
    }

    /// The robot builds its signalling JSON by hand and leaves raw newlines
    /// inside the `sdp` string, which strict JSON rejects. Try the text as-is
    /// first, then escape control characters that sit inside string literals.
    private static func decodeObject(_ text: String) -> [String: Any]? {
        if let data = text.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return object
        }
        let repaired = escapeControlCharactersInsideStrings(text)
        guard let data = repaired.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }

    private static func escapeControlCharactersInsideStrings(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count + 64)
        var inString = false
        var escaped = false
        for character in text {
            if escaped {
                out.append(character)
                escaped = false
                continue
            }
            if inString {
                switch character {
                case "\\":
                    out.append(character)
                    escaped = true
                case "\"":
                    out.append(character)
                    inString = false
                case "\n":
                    out.append("\\n")
                case "\r":
                    out.append("\\r")
                case "\t":
                    out.append("\\t")
                default:
                    out.append(character)
                }
            } else {
                if character == "\"" { inString = true }
                out.append(character)
            }
        }
        return out
    }

    /// Messages without `type` are still accepted. A candidate field is a
    /// candidate. An SDP that uses DTLS `a=setup:active` is an answer; other
    /// SDP is treated as an offer.
    private static func inferredType(_ explicit: String?, sdp: String?, candidate: String?) -> String? {
        if let explicit, !explicit.isEmpty { return explicit }
        if let candidate, !candidate.isEmpty { return "candidate" }
        guard let sdp, !sdp.isEmpty else { return nil }
        if sdp.contains("a=setup:active") { return "answer" }
        return "offer"
    }

    private static func int32(_ value: Any?) -> Int32? {
        if let number = value as? NSNumber { return number.int32Value }
        if let number = value as? Int { return Int32(number) }
        return nil
    }
}

enum SignalingJSON {
    enum Scalar {
        case string(String)
        case int(Int)
        case bool(Bool)

        var json: String {
            switch self {
            case .string(let value):
                return "\"\(escape(value))\""
            case .int(let value):
                return String(value)
            case .bool(let value):
                return value ? "true" : "false"
            }
        }

        /// 【2026-12-14 修】必须按 **Unicode 标量**逐个数，不能按 `Character` 数。
        ///
        /// 踩过的坑：Swift 把 `"\r\n"` 视为**一个** Character（一个字素簇），
        /// 于是 `case "\n"` 和 `case "\r"` 两个分支**都匹配不到**，落进 `default` 原样输出，
        /// 结果 JSON 字符串里出现真实换行。机器人用 `BufferedReader.readLine()` 按行读，
        /// 只拿到 `{"sdp":"v=0`（`DirectClient` 报 "Unterminated string at character 11"），
        /// 整条 answer 报废 → 协商不成立 → 机器人 30 秒后 `onConnectionError`。
        ///
        /// 为什么以前没炸：看家的 offer 发送前经过 `PlanBOfferAligner.align()`，
        /// CRLF 已被拍平成单个 `\n`，恰好绕开这个坑；建图的 answer 是原样 SDP（带 CRLF）。
        private func escape(_ value: String) -> String {
            var out = ""
            for scalar in value.unicodeScalars {
                switch scalar.value {
                case 0x5C: out += "\\\\"   // \
                case 0x22: out += "\\\""   // "
                case 0x0A: out += "\\n"
                case 0x0D: out += "\\r"
                case 0x09: out += "\\t"
                default: out.unicodeScalars.append(scalar)
                }
            }
            return out
        }
    }

    static func object(_ fields: [(String, Scalar)]) -> String {
        let body = fields.map { "\"\($0.0)\":\($0.1.json)" }.joined(separator: ",")
        return "{\(body)}"
    }

    /// 自检：序列化结果必须能被严格 JSON 解析器接受。
    /// CRLF 那个 bug 如果当时有这一条，日志里当场就能看见，不用去机器人上翻 logcat。
    static func isValid(_ json: String) -> Bool {
        guard let data = json.data(using: .utf8) else { return false }
        return (try? JSONSerialization.jsonObject(with: data)) != nil
    }
}

/// Puts audio, then video, then data into a Plan B offer and names the mids
/// `audio` / `video` / `data`. Used when the generated offer still has numeric
/// mids (`BUNDLE 0 1 2`) or video before audio.
enum PlanBOfferAligner {
    struct Result {
        var sdp: String
        var changed: Bool
    }

    static func align(_ sdp: String, legacyData: Bool = true) -> Result {
        let normalized = sdp.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last?.isEmpty == true { lines.removeLast() }

        var session: [String] = []
        var sections: [[String]] = []
        var current: [String] = []
        var inMedia = false
        for line in lines {
            if line.hasPrefix("m=") {
                if inMedia { sections.append(current) }
                current = [line]
                inMedia = true
            } else if inMedia {
                current.append(line)
            } else {
                session.append(line)
            }
        }
        if inMedia { sections.append(current) }

        let rank = ["audio": 0, "video": 1, "data": 2, "other": 3]
        let sorted = sections.sorted { rank[kind($0), default: 3] < rank[kind($1), default: 3] }
        let aligned = sorted
            .map { legacyData ? legacyDataSection(withOfficialMid($0)) : withOfficialMid($0) }
        let names = aligned.map(kind).filter { $0 != "other" }
        var newSession: [String] = []
        var sawBundle = false
        var sawMsid = false
        for line in session where line != "a=extmap-allow-mixed" {
            if line.hasPrefix("a=group:BUNDLE") {
                newSession.append("a=group:BUNDLE \(names.joined(separator: " "))")
                sawBundle = true
            } else if line.hasPrefix("a=msid-semantic:") {
                newSession.append("a=msid-semantic: WMS ARDAMS")
                sawMsid = true
            } else {
                newSession.append(line)
            }
        }
        if !sawBundle {
            newSession.append("a=group:BUNDLE \(names.joined(separator: " "))")
        }
        if !sawMsid {
            newSession.append("a=msid-semantic: WMS ARDAMS")
        }
        let rebuilt = (newSession + aligned.flatMap { $0 }).joined(separator: "\r\n") + "\r\n"
        let original = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !$0.isEmpty }.joined(separator: "\r\n") + "\r\n"
        return Result(sdp: rebuilt, changed: rebuilt != original)
    }

    /// Which video codec and settings the two sides actually agreed on. Without
    /// this the call log only says "connected", which hides whether the robot is
    /// encoding software VP8 or hardware H264.
    static func videoCodecSummary(_ sdp: String) -> String {
        let normalized = sdp.replacingOccurrences(of: "\r\n", with: "\n")
        var payloads: [String] = []
        var codecs: [String: String] = [:]
        var formats: [String: String] = [:]
        for rawLine in normalized.split(separator: "\n") {
            let line = String(rawLine)
            if line.hasPrefix("m=video") {
                payloads = line.split(separator: " ").dropFirst(3).map(String.init)
            } else if line.hasPrefix("a=rtpmap:") {
                let rest = line.dropFirst("a=rtpmap:".count)
                let parts = rest.split(separator: " ", maxSplits: 1)
                if parts.count == 2 { codecs[String(parts[0])] = String(parts[1]) }
            } else if line.hasPrefix("a=fmtp:") {
                let rest = line.dropFirst("a=fmtp:".count)
                let parts = rest.split(separator: " ", maxSplits: 1)
                if parts.count == 2 { formats[String(parts[0])] = String(parts[1]) }
            }
        }
        guard let first = payloads.first else { return "没有视频段" }
        let codec = codecs[first] ?? "pt\(first)"
        if let fmtp = formats[first] {
            return "\(codec) · \(fmtp.prefix(80))"
        }
        return "\(codec)（无 fmtp）"
    }

    static func bundleNames(_ sdp: String) -> [String] {
        for line in sdp.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n") where line.hasPrefix("a=group:BUNDLE") {
            return line.dropFirst("a=group:BUNDLE".count).split(separator: " ").map { String($0) }.filter { !$0.isEmpty }
        }
        return []
    }

    static func mLineOrder(_ sdp: String) -> [String] {
        sdp.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n").compactMap { line in
            if line.hasPrefix("m=audio") { return "audio" }
            if line.hasPrefix("m=video") { return "video" }
            if line.hasPrefix("m=application") { return "data" }
            return nil
        }
    }

    private static func kind(_ section: [String]) -> String {
        guard let first = section.first else { return "other" }
        if first.hasPrefix("m=audio") { return "audio" }
        if first.hasPrefix("m=video") { return "video" }
        if first.hasPrefix("m=application") { return "data" }
        return "other"
    }

    private static func withOfficialMid(_ section: [String]) -> [String] {
        let mid = kind(section)
        guard mid != "other" else { return section }
        var replaced = false
        var out = section.map { line -> String in
            if line.hasPrefix("a=mid:") {
                replaced = true
                return "a=mid:\(mid)"
            }
            return line
        }
        if !replaced, !out.isEmpty {
            out.insert("a=mid:\(mid)", at: min(1, out.count))
        }
        return out
    }

    /// The robot's stack is old: it wants `m=application 9 DTLS/SCTP 5000` plus
    /// `a=sctpmap:5000 webrtc-datachannel 1024`. WebRTC 137 emits the newer
    /// `webrtc-datachannel` fmt with `a=sctp-port`, which the robot answers with
    /// `m=application 0` (rejected). Rewrite the data section to the old form.
    private static func legacyDataSection(_ section: [String]) -> [String] {
        guard kind(section) == "data" else { return section }
        var out: [String] = []
        var wroteSctpMap = false
        for line in section {
            if line.hasPrefix("m=application") {
                out.append("m=application 9 DTLS/SCTP 5000")
            } else if line.hasPrefix("a=sctp-port:") {
                out.append("a=sctpmap:5000 webrtc-datachannel 1024")
                wroteSctpMap = true
            } else if line.hasPrefix("a=max-message-size:") {
                continue
            } else if line.hasPrefix("a=sctpmap:") {
                wroteSctpMap = true
                out.append(line)
            } else {
                out.append(line)
            }
        }
        if !wroteSctpMap {
            out.append("a=sctpmap:5000 webrtc-datachannel 1024")
        }
        return out
    }
}
