import Foundation

enum CallStyle: String, Codable, CaseIterable, Identifiable {
    /// `video_call=false` and `home_camera=true`.
    /// mock_all.py notes this is the branch that opens the official callee UI
    /// through HomeCamPriorityCheckService.
    case homeCamera
    /// `video_call=true`. Contacts-table branch. The fake cloud already has
    /// cus_id LOCAL-CUSID-0001 inserted as a contact on the gold-sample robot.
    case videoCall

    var id: String { rawValue }

    var title: String {
        switch self {
        case .homeCamera: return "看家"
        case .videoCall: return "视频电话"
        }
    }
}

struct AppSettings: Codable, Equatable {
    var host: String = "192.168.1.240"
    var port: Int = 443
    /// When non-empty, requests use this hostname instead of `host`.
    /// Phone DNS must resolve it to the fake-cloud machine.
    var domainOverride: String = ""
    /// Accept the fake-cloud self-signed certificate inside URLSession.
    /// Off means the system trust store decides (install the fake-cloud CA).
    var trustSelfSigned: Bool = true
    var robotUID: String = FakeCloudIdentity.robotUID
    var callStyle: CallStyle = .homeCamera
    /// Which media strategy to use. See `MediaStrategy`.
    var strategy: Int = 1
    /// The robot may blacklist a caller right after a hangup, so hanging up
    /// before every call is risky. Off by default.
    var hangupBeforeCall: Bool = false
    /// The robot turns its own TCP candidates off; STUN is useless on a LAN and
    /// adds noise. Off by default.
    var useStun: Bool = false
    /// Ask the robot to encode no bigger than 720p by capping max-fs in our
    /// offer. Its VP8 encoder is software, so a smaller frame is cheaper.
    /// Off by default because it changes the negotiated SDP.
    var limitVideoQuality: Bool = false
    /// Put H264 first in our video offer, the way the official app reorders the
    /// robot's offer. The robot only has a hardware H264 encoder, so this is the
    /// difference between offloaded and software encoding.
    var preferH264: Bool = true

    private static let storageKey = "zenbohomecam.settings"

    init() {}

    enum CodingKeys: String, CodingKey {
        case host, port, domainOverride, trustSelfSigned, robotUID, callStyle
        case strategy, hangupBeforeCall, useStun, limitVideoQuality, preferH264
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        host = try container.decodeIfPresent(String.self, forKey: .host) ?? "192.168.1.240"
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? 443
        domainOverride = try container.decodeIfPresent(String.self, forKey: .domainOverride) ?? ""
        trustSelfSigned = try container.decodeIfPresent(Bool.self, forKey: .trustSelfSigned) ?? true
        robotUID = try container.decodeIfPresent(String.self, forKey: .robotUID) ?? FakeCloudIdentity.robotUID
        callStyle = try container.decodeIfPresent(CallStyle.self, forKey: .callStyle) ?? .homeCamera
        strategy = try container.decodeIfPresent(Int.self, forKey: .strategy) ?? 1
        hangupBeforeCall = try container.decodeIfPresent(Bool.self, forKey: .hangupBeforeCall) ?? false
        useStun = try container.decodeIfPresent(Bool.self, forKey: .useStun) ?? false
        limitVideoQuality = try container.decodeIfPresent(Bool.self, forKey: .limitVideoQuality) ?? false
        preferH264 = try container.decodeIfPresent(Bool.self, forKey: .preferH264) ?? true
    }

    static func load() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return settings
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}

/// Bundled hypotheses. The user flips between them on the phone and reports
/// which one shows video or moves the head.
struct MediaStrategy {
    var title: String
    var detail: String
    var includeAudio: Bool
    var includeVideo: Bool
    var includeData: Bool
    var legacyData: Bool
    var offerDelay: TimeInterval

    static let all: [MediaStrategy] = [
        MediaStrategy(
            title: "A 官方看家",
            detail: "只发视频+数据通道，完全照官方安卓的请求形状。",
            includeAudio: false, includeVideo: true, includeData: true,
            legacyData: true, offerDelay: 0.35
        ),
        MediaStrategy(
            title: "B 音视频+通道（老写法）",
            detail: "音频、视频、数据通道都发，数据段用机器人认识的老写法。",
            includeAudio: true, includeVideo: true, includeData: true,
            legacyData: true, offerDelay: 0.35
        ),
        MediaStrategy(
            title: "C 音视频+通道（新写法）",
            detail: "同 B，但数据段用画面库原生写法（不改写）。",
            includeAudio: true, includeVideo: true, includeData: true,
            legacyData: false, offerDelay: 0.35
        ),
        MediaStrategy(
            title: "D 等机器人先发",
            detail: "先等 2 秒；机器人自己发请求就回答它，否则自己发。",
            includeAudio: true, includeVideo: true, includeData: true,
            legacyData: true, offerDelay: 2.0
        ),
        MediaStrategy(
            title: "E 只发视频（不带通道）",
            detail: "诊断用：完全不提数据通道。若这条能出画面，说明是通道那一段把机器人搞挂了。",
            includeAudio: false, includeVideo: true, includeData: false,
            legacyData: true, offerDelay: 0.35
        ),
    ]

    static func at(_ index: Int) -> MediaStrategy {
        guard index >= 0 && index < all.count else { return all[1] }
        return all[index]
    }
}
