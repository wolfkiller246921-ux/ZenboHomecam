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
    /// Must default to 0 (B): a fresh install with 1 would land on E, which has
    /// no data channel and therefore no remote control.
    var strategy: Int = 0
    /// The robot may blacklist a caller right after a hangup, so hanging up
    /// before every call is risky. Off by default.
    var hangupBeforeCall: Bool = false
    /// The robot turns its own TCP candidates off; STUN is useless on a LAN and
    /// adds noise. Off by default.
    var useStun: Bool = false

    private static let storageKey = "zenbohomecam.settings"

    init() {}

    enum CodingKeys: String, CodingKey {
        case host, port, domainOverride, trustSelfSigned, robotUID, callStyle
        case strategy, hangupBeforeCall, useStun
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        host = try container.decodeIfPresent(String.self, forKey: .host) ?? "192.168.1.240"
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? 443
        domainOverride = try container.decodeIfPresent(String.self, forKey: .domainOverride) ?? ""
        trustSelfSigned = try container.decodeIfPresent(Bool.self, forKey: .trustSelfSigned) ?? true
        robotUID = try container.decodeIfPresent(String.self, forKey: .robotUID) ?? FakeCloudIdentity.robotUID
        callStyle = try container.decodeIfPresent(CallStyle.self, forKey: .callStyle) ?? .homeCamera
        // The list is now [B, E]; the old one was [A, B, C, D, E]. Map old
        // indices onto the new two so a saved 4 (E) still means E.
        let saved = try container.decodeIfPresent(Int.self, forKey: .strategy) ?? 0
        strategy = (saved == 4) ? 1 : 0
        hangupBeforeCall = try container.decodeIfPresent(Bool.self, forKey: .hangupBeforeCall) ?? false
        useStun = try container.decodeIfPresent(Bool.self, forKey: .useStun) ?? false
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
            title: "B 音视频+通道",
            detail: "音频、视频、数据通道都发，数据段用机器人认识的老写法。日常用这个。",
            includeAudio: true, includeVideo: true, includeData: true,
            legacyData: true, offerDelay: 0.35
        ),
        MediaStrategy(
            title: "E 只发视频（诊断）",
            detail: "诊断用：完全不提数据通道。画面出不来时用它判断是不是通道把机器人搞挂。注意：这条没有遥控。",
            includeAudio: false, includeVideo: true, includeData: false,
            legacyData: true, offerDelay: 0.35
        ),
    ]

    /// 【2026-12-11】建图专用：机器人发 offer、我们只应答，SDP 里**不能多出音视频段**。
    ///
    /// 建图链路上机器人只谈 `SLAM user` 这一个数据通道。answer 若带上额外的 m= 段
    /// （audio/video），和 offer 对不齐，`setRemoteDescription` 之后协商直接失败。
    /// 所以这里三个 include 全关，`offerDelay` 也无意义（建图不发本地 offer）。
    static let slam = MediaStrategy(
        title: "S 建图（纯通道）",
        detail: "建图专用：机器人发 offer，本机只应答数据通道，不提音视频。",
        includeAudio: false, includeVideo: false, includeData: false,
        legacyData: false, offerDelay: 0
    )

    static func at(_ index: Int) -> MediaStrategy {
        // Out-of-range must fall back to B (the working one), not to E.
        guard index >= 0 && index < all.count else { return all[0] }
        return all[index]
    }
}
