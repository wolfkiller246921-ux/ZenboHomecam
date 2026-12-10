import Foundation
import UIKit

// MARK: - 数据模型

/// 一个可执行技能。key 是机器人侧的稳定契约，改名不影响。
struct SkillItem: Identifiable, Equatable {
    let key: String
    let name: String
    let hint: String
    let kind: String

    var id: String { key }

    /// 会让机器人真的走动的技能：跟随 / 过来 / 派对 / 手势。
    /// 这几项点之前 UI 要再问一句，其余直接执行。
    var movesRobot: Bool { kind == "plugin" }
}

struct SkillGroup: Identifiable, Equatable {
    let name: String
    let items: [SkillItem]

    var id: String { name }
}

/// 相册里的一张。缩略图和原图是同一个文件 —— 假云端不上传 thumbnail
/// （`thumb` 字段恒为字符串 "null"），所以这里只有原图。
struct PhotoItem: Identifiable, Equatable {
    let fileUUID: String
    let fileName: String
    let time: String
    let kind: String

    var id: String { fileUUID }
}

// MARK: - 家长监护常量（照抄官方，别自己编）

/// 档位和文案全部来自官方 `ParentalControlSettingsActivity` 与
/// `avatar/resources/res/values-zh-rCN/strings.xml`。
enum ParentalControl {
    /// 儿童使用时间：15 / 30 / 60 / 90 分钟。
    static let childOptions = [15, 30, 60, 90]
    /// 锁定时间：10 / 20 / 30 / 60 分钟。
    static let lockOptions = [10, 20, 30, 60]

    /// 官方那五句可选"传话"（`parentControl_TTS`）。
    static let ttsPresets = [
        "Zenbo累了，我们来休息一下吧!",
        "该吃饭啰~",
        "我们说好的，该休息啰!",
        "Zenbo困了，该睡觉啰!",
        "起来动一动吧",
    ]

    /// 官方 `NotificationHelper.NOTIFICATION_CATEGORY` 的三个动作名。
    static let ready = "ACTION_READY_PARENT_CONTROL"
    static let start = "ACTION_START_PARENT_CONTROL"
    static let finish = "ACTION_FINISH_PARENT_CONTROL"

    /// 机器人端 GcmEventService 只看 `type` + `category`，2 = 通知类消息。
    static let messageType = 2
}

// MARK: - 三个二级页共用的服务

/// 「更多」页签的网络层：相册走假云端 443，技能走机器人 8765，
/// 家长监护发一条推送让机器人自己执行。
///
/// 为什么单独一个 ObservableObject 而不是塞进 RobotService：
/// 这三件事彼此独立，也都不参与通话状态机。放一起是为了让 `RobotService`
/// 保持"通话 + 音乐 + 视频"的职责，不再长胖。
@MainActor
final class MoreService: ObservableObject {

    // 技能
    @Published var skillGroups: [SkillGroup] = []
    @Published var skillMessage = ""
    @Published var skillsLoading = false
    @Published var lastSkillSay = ""
    @Published var runningKey = ""

    // 念文字
    @Published var sayText = ""
    @Published var sayMessage = ""

    // 相册
    @Published var photos: [PhotoItem] = []
    @Published var albumMessage = ""
    @Published var albumLoading = false
    @Published var images: [String: UIImage] = [:]
    @Published var loadingImage = ""

    // 家长监护
    @Published var parentMessage = ""
    @Published var parentBusy = false

    private var api: RobotWebAPI?
    private var apiHost = ""
    private var apiPort = 0

    // MARK: 连接

    /// 技能走 8765，所以要登录一次。cookie 存在共享存储里，
    /// 和 RobotService 那边同一个会话，互不影响。
    func attach(host: String, port: Int, password: String) async {
        if api != nil, apiHost == host, apiPort == port { return }
        apiHost = host
        apiPort = port
        let client = RobotWebAPI(host: host, port: port)
        api = client
        _ = try? await client.login(password: password)
    }

    // MARK: 技能

    func loadSkills() async {
        guard let api else {
            skillMessage = "还没连上机器人 8765"
            return
        }
        skillsLoading = true
        defer { skillsLoading = false }
        do {
            let result = try await api.get("/skills")
            let raw = result["groups"] as? [[String: Any]] ?? []
            skillGroups = raw.compactMap { group in
                guard let name = group["name"] as? String else { return nil }
                let rawItems = group["items"] as? [[String: Any]] ?? []
                let items = rawItems.compactMap { item -> SkillItem? in
                    guard let key = item["key"] as? String else { return nil }
                    return SkillItem(
                        key: key,
                        name: item["name"] as? String ?? key,
                        hint: item["hint"] as? String ?? "",
                        kind: item["kind"] as? String ?? ""
                    )
                }
                guard !items.isEmpty else { return nil }
                return SkillGroup(name: name, items: items)
            }
            if skillGroups.isEmpty {
                skillMessage = "机器人没返回技能。APK 是旧版（需要 4.9.269 以上）。"
            } else {
                skillMessage = ""
            }
        } catch {
            skillGroups = []
            skillMessage = error.localizedDescription
        }
    }

    /// 执行一个技能。返回要显示给用户的一句话。
    @discardableResult
    func runSkill(_ key: String, text: String = "") async -> String {
        guard let api else { return "还没连上机器人 8765" }
        runningKey = key
        defer { runningKey = "" }
        do {
            var form = ["key": key]
            if !text.isEmpty { form["text"] = text }
            let result = try await api.post("/skill", form: form)
            let ok = result["ok"] as? Bool ?? false
            let say = result["say"] as? String ?? result["msg"] as? String ?? ""
            lastSkillSay = say
            return ok ? (say.isEmpty ? "好了" : say) : "没成功：\(say.isEmpty ? "机器人没接住" : say)"
        } catch {
            lastSkillSay = error.localizedDescription
            return "没成功：\(error.localizedDescription)"
        }
    }

    /// 念文字：官方 TTS，走同一个 /skill 通道（key = say）。
    @discardableResult
    func sayTextOnRobot() async -> String {
        let text = sayText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            sayMessage = "先输入要念的文字"
            return sayMessage
        }
        let reply = await runSkill("say", text: text)
        sayMessage = reply
        return reply
    }

    @discardableResult
    func stopSaying() async -> String {
        sayMessage = await runSkill("say.stop")
        return sayMessage
    }

    // MARK: 相册

    func loadAlbum(endpoint: CloudEndpoint, trust: Bool) async {
        albumLoading = true
        defer { albumLoading = false }
        do {
            let data = try await cloudRequest(
                endpoint: endpoint,
                trust: trust,
                path: "/api/FS/getfilelist",
                method: "POST"
            )
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                albumMessage = "相册返回的不是 JSON"
                return
            }
            let rows = object["rows"] as? [[String: Any]] ?? []
            photos = rows.compactMap { row in
                guard let uuid = row["fileuuid"] as? String, !uuid.isEmpty else { return nil }
                return PhotoItem(
                    fileUUID: uuid,
                    fileName: row["filename"] as? String ?? uuid,
                    time: row["start_time"] as? String ?? "",
                    kind: row["filetype"] as? String ?? ""
                )
            }
            albumMessage = photos.isEmpty ? "相册是空的。看家截图和录像完成后才会出现在这里。" : ""
            await loadMissingImages(endpoint: endpoint, trust: trust)
        } catch {
            photos = []
            albumMessage = error.localizedDescription
        }
    }

    /// 只补没下载过的那几张，避免每次刷新重下一遍。
    private func loadMissingImages(endpoint: CloudEndpoint, trust: Bool) async {
        for photo in photos where images[photo.fileUUID] == nil {
            if let image = await image(for: photo, endpoint: endpoint, trust: trust) {
                images[photo.fileUUID] = image
            }
        }
    }

    func image(for photo: PhotoItem, endpoint: CloudEndpoint, trust: Bool) async -> UIImage? {
        if let cached = images[photo.fileUUID] { return cached }
        loadingImage = photo.fileUUID
        defer { loadingImage = "" }
        do {
            let data = try await cloudRequest(
                endpoint: endpoint,
                trust: trust,
                path: "/api/FS/downloadbyfileid?fileuuid=\(photo.fileUUID)",
                method: "GET"
            )
            guard let image = UIImage(data: data) else { return nil }
            images[photo.fileUUID] = image
            return image
        } catch {
            albumMessage = error.localizedDescription
            return nil
        }
    }

    // MARK: 家长监护

    /// 发一条家长监护推送，让机器人自己去执行。
    ///
    /// 为什么不直接写机器人的 provider：`robot.asus.com.robotprofileprovider.read/.write`
    /// 是 `signature|privileged`，apitester 申请不到。而官方手机端本来就是发消息让机器人自己做，
    /// 我们只是把"华硕云"换成了假云端，中间环节更短。
    ///
    /// 消息结构（`GcmEventService:216-238`）：
    /// 外层 `{from, date, message}`，内层 message 是**字符串**，再解一次得
    /// `{type:2, category, attachment}`，attachment 里才是时长与传话。
    func sendParental(
        category: String,
        childMinutes: Int,
        lockMinutes: Int,
        tts: String,
        endpoint: CloudEndpoint,
        trust: Bool
    ) async {
        parentBusy = true
        defer { parentBusy = false }

        let attachment: [String: Any] = [
            "limit_duration": childMinutes * 60_000,
            "lock_duration": lockMinutes * 60_000,
            "limit_packagenames": [String](),
            "parentControl_TTS": tts,
        ]
        let inner: [String: Any] = [
            "type": ParentalControl.messageType,
            "category": category,
            "attachment": Self.jsonString(attachment),
        ]
        let envelope: [String: Any] = [
            "from": FakeCloudIdentity.cusId,
            "date": Self.gmtDateString(),
            "message": Self.jsonString(inner),
        ]

        // 官方手机端就是用这四个字段发的（ARserverHelper.sendPushMessageV2:1417-1428）。
        // To 填机器人的 topic —— 假云端只有一个 CUSID，机器人和手机共用它。
        let form: [String: String] = [
            "From": FakeCloudIdentity.cusId,
            "To": FakeCloudIdentity.cusId,
            "Message": Self.jsonString(envelope),
            "App_Package": "com.asus.robot.communicator",
        ]

        do {
            _ = try await cloudRequest(
                endpoint: endpoint,
                trust: trust,
                path: "/api/user/sendpushmessagev2",
                method: "POST",
                form: form
            )
            parentMessage = Self.describe(category, childMinutes, lockMinutes)
        } catch {
            parentMessage = "发不出去：\(error.localizedDescription)"
        }
    }

    private static func describe(_ category: String, _ child: Int, _ lock: Int) -> String {
        switch category {
        case ParentalControl.ready:
            return "已让机器人检查家长监护状态（只读，不改设置）"
        case ParentalControl.start:
            return "已发送：可用 \(child) 分钟，之后锁定 \(lock) 分钟"
        case ParentalControl.finish:
            return "已发送解除"
        default:
            return "已发送"
        }
    }

    // MARK: 底层请求（假云端 443，自签证书）

    private func cloudRequest(
        endpoint: CloudEndpoint,
        trust: Bool,
        path: String,
        method: String,
        form: [String: String]? = nil
    ) async throws -> Data {
        let url = try endpoint.url(path: path)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let form {
            let body = form
                .map { key, value in
                    "\(esc(key))=\(esc(value))"
                }
                .joined(separator: "&")
            request.httpBody = Data(body.utf8)
            request.setValue(
                "application/x-www-form-urlencoded; charset=utf-8",
                forHTTPHeaderField: "Content-Type"
            )
        } else if method == "POST" {
            request.httpBody = Data()
        }

        let delegate = ServerTrustDelegate(trustSelfSigned: trust)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CloudError("\(path) 没有 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CloudError("\(path) → HTTP \(http.statusCode)")
        }
        return data
    }

    private func esc(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func jsonString(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: []),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    /// 机器人用 `M/d/yyyy h:mm:ss a`（GMT）算 server_time_offset，格式错了时差会跑偏。
    private static func gmtDateString() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "M/d/yyyy h:mm:ss a"
        return formatter.string(from: Date())
    }
}
