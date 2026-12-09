import Foundation
import WebRTC

/// Caller-side media for the official homecam session.
///
/// The fake cloud only forwards `send_msg` to the other peer as `send_msg_client`.
/// This phone is the offerer. The offer uses WebRTC's normal RTCP mux (`require`);
/// it does not strip `a=rtcp-mux` and it does not talk to port 8765.
///
/// Signaling JSON is a string: `type` is `offer`, `answer`, `candidate`, or
/// `*_media_status`. Head and walk lines go out on the DataChannel, not Socket.IO.
final class HomecamMediaSession: NSObject {
    var onSend: ((String) -> Void)?
    var onLog: ((String) -> Void)?
    var onVideoTrack: ((RTCVideoTrack?) -> Void)?
    var onDataChannelOpen: ((Bool) -> Void)?

    private var factory: RTCPeerConnectionFactory?
    private var peerConnection: RTCPeerConnection?
    private var localChannel: RTCDataChannel?
    private var remoteChannel: RTCDataChannel?
    private var videoTrack: RTCVideoTrack?
    private var started = false
    private var hasRemoteDescription = false
    private var pendingSignals: [String] = []
    private var pendingCandidates: [RTCIceCandidate] = []
    private let stunURL = "stun:stun.l.google.com:19302"

    func startOfferIfNeeded() {
        onMain { [weak self] in
            guard let self, !self.started else { return }
            self.started = true
            self.openPeerConnection()
            self.drainSignals()
        }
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
            self.videoTrack = nil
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
        _ = RTCInitializeSSL()
        let encoder = RTCDefaultVideoEncoderFactory()
        let decoder = RTCDefaultVideoDecoderFactory()
        let factory = RTCPeerConnectionFactory(encoderFactory: encoder, decoderFactory: decoder)
        self.factory = factory

        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.rtcpMuxPolicy = .require
        config.bundlePolicy = .maxBundle
        config.continualGatheringPolicy = .gatherContinually
        config.iceServers = [RTCIceServer(urlStrings: [stunURL])]

        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            onLog?("建不起 RTCPeerConnection")
            started = false
            return
        }
        peerConnection = pc

        let video = RTCRtpTransceiverInit()
        video.direction = .recvOnly
        _ = pc.addTransceiver(of: .video, init: video)
        let audio = RTCRtpTransceiverInit()
        audio.direction = .recvOnly
        _ = pc.addTransceiver(of: .audio, init: audio)

        let channelConfig = RTCDataChannelConfiguration()
        channelConfig.isOrdered = true
        if let channel = pc.dataChannel(forLabel: "dataChannel", configuration: channelConfig) {
            channel.delegate = self
            localChannel = channel
        }

        let audioSession = RTCAudioSession.sharedInstance()
        audioSession.useManualAudio = false
        audioSession.isAudioEnabled = true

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
                if let error {
                    self.onLog?("创建 offer 失败：\(error.localizedDescription)")
                    return
                }
                guard let sdp else {
                    self.onLog?("创建 offer 没有 SDP")
                    return
                }
                self.peerConnection?.setLocalDescription(sdp) { [weak self] error in
                    self?.onMain {
                        guard let self else { return }
                        if let error {
                            self.onLog?("设置本地 offer 失败：\(error.localizedDescription)")
                            return
                        }
                        self.emit(["type": "offer", "sdp": sdp.sdp])
                        self.emit(["type": "video_media_status", "enable": true])
                        self.emit(["type": "audio_media_status", "enable": true])
                        self.onLog?("已发送 offer")
                    }
                }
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
            onLog?("无法解析信令 \(text.prefix(120))")
            return
        }
        switch signal.type {
        case "answer", "pranswer":
            guard let sdp = signal.sdp else {
                onLog?("answer 没有 sdp")
                return
            }
            let description = RTCSessionDescription(type: .answer, sdp: sdp)
            peerConnection?.setRemoteDescription(description) { [weak self] error in
                self?.onMain {
                    guard let self else { return }
                    if let error {
                        self.onLog?("设置 answer 失败：\(error.localizedDescription)")
                        return
                    }
                    self.hasRemoteDescription = true
                    self.flushCandidates()
                    self.onLog?("已设置 answer")
                }
            }
        case "offer":
            onLog?("收到对端 offer。本机保持主叫，不改成 answerer。")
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

    private func emit(_ object: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            onLog?("无法编码信令")
            return
        }
        onSend?(text)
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

    private func attach(video track: RTCVideoTrack?) {
        guard videoTrack !== track else { return }
        videoTrack = track
        onVideoTrack?(track)
        if track != nil {
            onLog?("已接到机器人视频轨")
        }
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
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        onMain { [weak self] in
            guard let self else { return }
            let mid = candidate.sdpMid ?? "0"
            self.emit([
                "type": "candidate",
                "candidate": candidate.sdp,
                "sdpMid": mid,
                "sdpMLineIndex": Int(candidate.sdpMLineIndex),
                "id": mid,
                "label": Int(candidate.sdpMLineIndex),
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
        didAddReceiver rtpReceiver: RTCRtpReceiver,
        streams mediaStreams: [RTCMediaStream]
    ) {
        onMain { [weak self] in
            if let track = rtpReceiver.track as? RTCVideoTrack {
                self?.attach(video: track)
            } else if let track = mediaStreams.first?.videoTracks.first {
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
                self?.onLog?("数据通道已开")
            }
        }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary, let text = String(data: buffer.data, encoding: .utf8) else { return }
        onMain { [weak self] in
            guard let self else { return }
            if text.contains(DataChannelCommands.Heartbeat.fromRobot) {
                self.sendData(DataChannelCommands.Heartbeat.response, logSend: false)
            } else {
                self.onLog?("DC ← \(text.prefix(80))")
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
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else {
            return nil
        }
        var sdp = object["sdp"] as? String
        if sdp == nil, let payload = object["payload"] as? [String: Any] {
            sdp = payload["sdp"] as? String
        }
        if sdp == nil, let nested = object["sdp"] as? [String: Any] {
            sdp = nested["sdp"] as? String
        }
        return RtcInbound(
            type: type,
            sdp: sdp,
            candidate: object["candidate"] as? String,
            sdpMid: (object["sdpMid"] as? String) ?? (object["id"] as? String),
            sdpMLineIndex: int32(object["sdpMLineIndex"]) ?? int32(object["label"]),
            enable: object["enable"] as? Bool
        )
    }

    private static func int32(_ value: Any?) -> Int32? {
        if let number = value as? NSNumber { return number.int32Value }
        if let number = value as? Int { return Int32(number) }
        return nil
    }
}
