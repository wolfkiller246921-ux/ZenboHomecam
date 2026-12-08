import Foundation

/// Phase 3 command table, from the official avatar DataChannel (not port 8765).
///
/// Lines are sent on the RTC DataChannel after the media session exists.
/// Head commands are plain text: press sends `head_*_event_down`, release sends
/// `head_event_up`. Body commands are wrapped once more, the way
/// `CommonUtils.createJSONString` does:
/// `{"body_forward_event_down":"{\"translation\":\"0.1\",\"rotation\":\"0\",\"interval\":\"1\"}"}`.
///
/// TODO Phase 3: bind press-and-hold controls to `wrapped` / `plain` and write
/// the line to the DataChannel. Also answer `hc_heartbeat_message` with
/// `hc_heartbeat_response`. Do not emit these on Socket.IO and do not POST
/// them to `/head` or `/drive`.
enum DataChannelCommands {
    enum Head {
        static let up = "head_up_event_down"
        static let down = "head_down_event_down"
        static let left = "head_left_event_down"
        static let right = "head_right_event_down"
        static let stop = "head_event_up"
        static let reset = "HEAD_RESET_POSITION"
    }

    enum Body {
        static let forward = "body_forward_event_down"
        static let backward = "body_backward_event_down"
        static let left = "body_left_event_down"
        static let right = "body_right_event_down"
        static let forwardLeft = "body_forward_left_event_down"
        static let forwardRight = "body_forward_right_event_down"
        static let backwardLeft = "body_backward_left_event_down"
        static let backwardRight = "body_backward_right_event_down"
        static let stop = "body_event_up"
    }

    enum Action {
        static let takePicture = "TAKE_PICTURE"
        static let backToCharger = "BACK_CHARGING_SEAT"
        static let cancelBackToCharger = "BACK_CHARGING_CANCEL"
    }

    enum Heartbeat {
        static let fromRobot = "hc_heartbeat_message"
        static let response = "hc_heartbeat_response"
    }

    struct Velocity: Equatable {
        var translation: String
        var rotation: String
        var interval: String = "1"
    }

    /// Slow is the top row of the official table, fast is the bottom row.
    enum Speed {
        static let forwardSlow = Velocity(translation: "0.1", rotation: "0")
        static let forwardFast = Velocity(translation: "0.2", rotation: "0")
        static let backwardSlow = Velocity(translation: "-0.1", rotation: "0")
        static let backwardFast = Velocity(translation: "-0.2", rotation: "0")
        static let leftSlow = Velocity(translation: "0", rotation: "-0.15")
        static let leftFast = Velocity(translation: "0", rotation: "-0.5")
        static let rightSlow = Velocity(translation: "0", rotation: "0.15")
        static let rightFast = Velocity(translation: "0", rotation: "0.5")
        static let forwardLeftSlow = Velocity(translation: "0.1", rotation: "-0.2")
        static let forwardLeftFast = Velocity(translation: "0.2", rotation: "-0.1")
        static let forwardRightSlow = Velocity(translation: "0.1", rotation: "0.2")
        static let forwardRightFast = Velocity(translation: "0.2", rotation: "0.1")
        static let backwardLeftSlow = Velocity(translation: "-0.1", rotation: "-0.2")
        static let backwardLeftFast = Velocity(translation: "-0.2", rotation: "-0.1")
        static let backwardRightSlow = Velocity(translation: "-0.1", rotation: "0.2")
        static let backwardRightFast = Velocity(translation: "-0.2", rotation: "0.1")
    }

    static func plain(_ key: String) -> String { key }

    static func wrapped(_ key: String, velocity: Velocity) -> String {
        let inner: [String: String] = [
            "translation": velocity.translation,
            "rotation": velocity.rotation,
            "interval": velocity.interval,
        ]
        guard let innerData = try? JSONSerialization.data(withJSONObject: inner),
              let innerText = String(data: innerData, encoding: .utf8),
              let outerData = try? JSONSerialization.data(withJSONObject: [key: innerText]),
              let outerText = String(data: outerData, encoding: .utf8) else {
            return key
        }
        return outerText
    }
}
