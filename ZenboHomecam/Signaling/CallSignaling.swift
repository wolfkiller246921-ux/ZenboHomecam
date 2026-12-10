import Foundation

/// Socket.IO call signaling for Phase 1.
///
/// Assumptions, because `server.js` accepts the payloads without checking them:
///
/// - `authentication` is one object argument. The handler is
///   `socket.on('authentication', (data) => socket.emit('authenticated', {}))`.
///   The fake cloud does not inspect `data`. The fields below follow the
///   socketio-auth shape plus the ids `mock_all.py` actually issues:
///   `ticket` (login), `cusId` and `cusid` (same value, both casings show up
///   in the robot code), and `jwToken` from `/api/RtcUids/register`.
/// - `call` is four separate arguments: `[robotuid, room, extra, null]`.
///   `server.js` reads `(to, room, extra, _x)`. `extra` MUST be a JSON string.
///   The server copies it into the MQTT payload with `JSON.stringify`, and the
///   robot reads every field with `JSONObject.getString()`. A nested object
///   would make `getString("extra")` throw.
/// - The MQTT `caller` is hardcoded in `server.js` to `LOCAL-CUSID-0001`.
///   A different login cusId would not match the robot contact row.
/// - `hangup` is `[robotuid, room]`. The server falls back to the last call
///   target when the official app sends `[null, null]`; we send the real ids.
/// - `send_msg` / `send_msg_client` are the Phase 2 SDP bridge. The server
///   broadcasts `send_msg` to the other peer as `send_msg_client`.
enum CallSignaling {
    static func roomName() -> String {
        // Official homecam caller uses this room name. The fake cloud still
        // forwards it as MQTT room_name; the robot opened the callee page for
        // the earlier hc- rooms, but the gold SDP sessions use this one.
        "type_home_cam"
    }

    static func authenticationBody(cusId: String, ticket: String, jwToken: String?) -> [String: Any] {
        var body: [String: Any] = [
            "ticket": ticket,
            "cusId": cusId,
            "cusid": cusId,
        ]
        if let jwToken, !jwToken.isEmpty {
            body["jwToken"] = jwToken
        }
        return body
    }

    /// String placed in `call`'s third argument and then in MQTT `extra`.
    static func extraJSON(style: CallStyle, cusId: String, robotUID: String) -> String {
        var object: [String: Any] = [
            "type": 2,
            "cusid": cusId,
            "robotuid": robotUID,
            "nickname": FakeCloudIdentity.nickname,
            "uuid": FakeCloudIdentity.userUUID,
        ]
        // `enable_video` is what the robot actually branches on. Without it the
        // field is simply absent, and `IncomingCallService.java:208` keeps
        // `mIsVideoCall` at its default `false`, so it draws the audio-only
        // popup and never turns its camera on. Values below mirror the official
        // app exactly:
        //   homecam   -> avatar/b.java:41-42   enable_video=false, enable_home_camera=true
        //   videocall -> videophone/CallActivity.java:329,350-351
        //                enable_video=<intent default true>, home_camera=false
        switch style {
        case .homeCamera:
            object["video_call"] = false
            object["home_camera"] = true
            object["enable_video"] = false
        case .videoCall:
            object["video_call"] = true
            object["home_camera"] = false
            object["enable_video"] = true
        }
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}
