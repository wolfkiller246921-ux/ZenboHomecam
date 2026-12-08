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

    private static let storageKey = "zenbohomecam.settings"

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
