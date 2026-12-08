import Foundation

/// Phase 2 hook. The fake cloud does not carry media.
/// One peer emits `send_msg`; `server.js` forwards it to the other as `send_msg_client`.
/// Message text is a JSON string whose `type` is `offer`, `answer`, `candidate`,
/// or a `*_media_status` variant.
///
/// TODO Phase 2: after `receive_call_ready` / `answer_client_ready`, open an
/// RTCPeerConnection as the caller (offerer), send the offer through `sendMsg`,
/// and apply inbound answer/candidates from `receiveSendMsgClient`.
/// Do not copy ZenboRemote's 8765 answerer or its RTCP-mux workaround.
/// Do not call `/rtcoffer` or `/rtcanswer`.
final class MediaSignalingStub {
    var send: ((String) -> Void)?
    private(set) var lastInbound: String = ""

    func receiveSendMsgClient(_ payload: String) {
        lastInbound = payload
    }

    func sendMsg(_ payload: String) {
        send?(payload)
    }
}
