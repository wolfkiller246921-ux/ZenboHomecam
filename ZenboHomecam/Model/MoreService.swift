import AVFoundation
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

/// 【0.6.35】官方本地人脸库的一条（id 是回执键，含义等实际录入后确认）。
struct FamilyFaceItem: Identifiable, Equatable {
    let id: String
    let value: Int
}

/// 相册里的一张。缩略图和原图是同一个文件 —— 假云端不上传 thumbnail
/// （`thumb` 字段恒为字符串 "null"），所以这里只有原图。
struct PhotoItem: Identifiable, Equatable {
    let fileUUID: String
    let fileName: String
    let time: String
    let kind: String

    var id: String { fileUUID }

    /// 【2026-12-10】FS 列表里混着 mp4（看家录像）和 jpg（截图）。
    /// 之前不分类型一律当图片解码，视频就变成灰框 —— 用户看到"8 张图 + 3 个灰框"。
    var isVideo: Bool {
        let n = fileName.lowercased()
        return n.hasSuffix(".mp4") || n.hasSuffix(".mov") || n.hasSuffix(".3gp")
    }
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

    /// 提醒（自写）：官方 `com.asus.robot.reminder` 已经在机器人上 pm disable，
    /// 这边直接调 8765 `/remind`，走的是 AlarmManager + 我们自己的悬浮窗。
    @Published var remindMinutes = 20
    @Published var remindText = ""

    // 相册
    @Published var photos: [PhotoItem] = []
    @Published var albumMessage = ""
    @Published var albumLoading = false
    @Published var images: [String: UIImage] = [:]
    @Published var loadingImage = ""
    /// 视频要先下载到临时文件才能播（假云端是自签证书，AVPlayer 直接用 URL 播会被拒）。
    @Published var videoFiles: [String: URL] = [:]
    @Published var loadingVideo = ""
    /// 录像的封面帧（格子里的缩略图）。
    @Published var videoThumbs: [String: UIImage] = [:]

    // 家长监护
    @Published var parentMessage = ""
    @Published var parentBusy = false
    @Published var parentStateLoading = false
    /// 0 空闲 / 1 儿童 / 2 锁定（与机器人 `parent_control.mode` 同义）
    @Published var parentMode = 0
    @Published var parentRemainSec = 0
    @Published var parentEndAt: Date?
    @Published var parentStateText = "还没读取"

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
        // 【0.6.38】登录失败（密码错 / 429 被锁 / 连不上）就别把半残 client 留着——
        // 以前 try? 吞掉错误，之后每个请求都 401 → 自动重登又失败，白白把 6 次输错额度烧光。
        do {
            let r = try await client.login(password: password)
            if (r["ok"] as? Bool) != true {
                api = nil; apiHost = ""; apiPort = 0
            }
        } catch {
            api = nil; apiHost = ""; apiPort = 0
        }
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

    /// 补没下载过的：图片解成 UIImage，录像生成封面帧。
    private func loadMissingImages(endpoint: CloudEndpoint, trust: Bool) async {
        for photo in photos {
            if photo.isVideo {
                if videoThumbs[photo.fileUUID] == nil {
                    _ = await videoThumb(for: photo, endpoint: endpoint, trust: trust)
                }
                continue
            }
            if images[photo.fileUUID] == nil,
               let image = await image(for: photo, endpoint: endpoint, trust: trust) {
                images[photo.fileUUID] = image
            }
        }
    }

    /// 录像封面帧：先确保视频下到本地，再用 AVAssetImageGenerator 抓第 1 秒。
    /// 之前格子只显示一个胶片图标，用户说"看不到预览"。
    func videoThumb(for photo: PhotoItem, endpoint: CloudEndpoint, trust: Bool) async -> UIImage? {
        if let cached = videoThumbs[photo.fileUUID] { return cached }
        guard let url = await loadVideo(photo, endpoint: endpoint, trust: trust) else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        let atOne = CMTime(seconds: 1, preferredTimescale: 600)
        let cg = (try? generator.copyCGImage(at: atOne, actualTime: nil))
            ?? (try? generator.copyCGImage(at: .zero, actualTime: nil))
        guard let cg else { return nil }
        let image = UIImage(cgImage: cg)
        videoThumbs[photo.fileUUID] = image
        return image
    }

    /// 把一段录像下到临时文件再播：假云端是自签证书，AVPlayer 直接给 https URL 会被拒。
    func loadVideo(_ photo: PhotoItem, endpoint: CloudEndpoint, trust: Bool) async -> URL? {
        if let cached = videoFiles[photo.fileUUID] { return cached }
        loadingVideo = photo.fileUUID
        defer { loadingVideo = "" }
        do {
            let data = try await cloudRequest(
                endpoint: endpoint,
                trust: trust,
                path: "/api/FS/downloadbyfileid?fileuuid=\(photo.fileUUID)",
                method: "GET"
            )
            let name = photo.fileName.isEmpty ? photo.fileUUID + ".mp4" : photo.fileName
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try data.write(to: url)
            videoFiles[photo.fileUUID] = url
            return url
        } catch {
            albumMessage = "视频下载失败：\(error.localizedDescription)"
            return nil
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

    /// 「过来」的受控自动开闸（用户 2026-12-10 选 B）。
    /// 机器人侧临时借 60 秒行走总闸，电量低于 20% 或正在充电会直接拒绝。
    @discardableResult
    func comeAuto() async -> String {
        guard let api else { return "还没连上机器人 8765" }
        do {
            let r = try await api.post("/comeauto", form: [:])
            let ok = r["ok"] as? Bool ?? false
            let msg = r["msg"] as? String ?? ""
            lastSkillSay = msg
            return ok ? msg : "没成功：\(msg)"
        } catch {
            return "没成功：\(error.localizedDescription)"
        }
    }

    // MARK: 提醒（自写）

    /// 定一个提醒。官方提醒程序 `com.asus.robot.reminder` 已在机器人上禁用，
    /// 这条走我们自己的实现：AlarmManager 定时 + 悬浮窗，重启会自动重挂。
    @discardableResult
    func setReminder() async -> String {
        let what = remindText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !what.isEmpty else { return "先写提醒什么" }
        guard let api else { return "还没连上机器人 8765" }
        do {
            let r = try await api.post("/remind", form: ["min": "\(remindMinutes)", "text": what])
            let ok = r["ok"] as? Bool ?? false
            let say = r["say"] as? String ?? r["msg"] as? String ?? ""
            let msg = ok ? (say.isEmpty ? "定好了" : say) : "没成功：\(say)"
            lastSkillSay = msg
            if ok { remindText = "" }
            return msg
        } catch {
            return "没成功：\(error.localizedDescription)"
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
            // 【2026-12-11 17:25 方案 4B】解除后不再让它开口。
            // 原做法是延迟 2.5 秒调 /skill say 播"已经解除家长监护了"，但官方解除时自己
            // 也会出声，两段 TTS 撞在一起 —— 用户实测"刚说一个好字就被掐断"。
            // 现在只用界面文案告知结果，机器人保持安静。
        } catch {
            parentMessage = "发不出去：\(error.localizedDescription)"
        }
    }

    private static func describe(_ category: String, _ child: Int, _ lock: Int) -> String {
        switch category {
        case ParentalControl.ready:
            // 【2026-12-11】READY 是「开始儿童使用时间」，不是只读检查
            return "已开始儿童时间：可用 \(child) 分钟，之后自动锁定 \(lock) 分钟"
        case ParentalControl.start:
            return "已立即锁定 \(lock) 分钟"
        case ParentalControl.finish:
            return "已解除家长监护"
        default:
            return "已发送"
        }
    }

    // MARK: 家长监护 · 读取当前状态（只读）

    /// 让机器人重传一次状态，再从假云端的"设置账本"里读回来。
    ///
    /// 链路（全部只读，不动设置）：
    /// 1. 调机器人 8765 `/parentctl` → 发 `com.asus.robot.communicator.action.UPDATE_PARENT_CONTROL`
    /// 2. 机器人 `MyReceiver:109-111` 收到 → `ParentControlHelper.uploadSettingsInfo`
    ///    （**只有表里有记录时才上传**，没记录就什么都不做）
    /// 3. 等约 1.2 秒，从云端 `settingzenwatch` GET `Category=parentControl`
    ///
    /// 回包字段由假云端按官方结构给：顶层 mode / mode_start_time / limit_duration / lock_duration。
    /// 依据：官方 `ParentalControlActivity.q()`（第 661~680 行）就是这么解析的。
    func refreshParental(endpoint: CloudEndpoint, trust: Bool, robotNowMs: Double) async {
        parentStateLoading = true
        defer { parentStateLoading = false }
        if let api { _ = try? await api.get("/parentctl") }
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        do {
            let data = try await cloudRequest(
                endpoint: endpoint,
                trust: trust,
                path: "/api/user/settingzenwatch",
                method: "POST",
                form: [
                    "CusID": FakeCloudIdentity.robotUID,
                    "Action": "GET",
                    "Category": "parentControl",
                    "JsonData": "",
                ]
            )
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            // 延迟 1.2 秒是等机器人上传，机器人时钟可能已经前进了，重新取一次更准。
            var now = robotNowMs
            if let fresh = await robotNowAfterRefresh(), fresh > 0 { now = fresh }
            applyParentState(
                mode: Self.intValue(obj["mode"]),
                startMs: Self.doubleValue(obj["mode_start_time"]),
                limitMs: Self.doubleValue(obj["limit_duration"]),
                lockMs: Self.doubleValue(obj["lock_duration"]),
                nowMs: now
            )
        } catch {
            parentStateText = "读取失败：\(error.localizedDescription)"
        }
    }

    /// 借 8765 的 /health 再取一次机器人时钟；拿不到就返回 0。
    private func robotNowAfterRefresh() async -> Double? {
        guard let api else { return nil }
        guard let h = try? await api.get("/health") else { return nil }
        if let n = h["now"] as? NSNumber { return n.doubleValue }
        if let n = h["now"] as? Double { return n }
        return nil
    }

    private func applyParentState(mode: Int, startMs: Double, limitMs: Double, lockMs: Double, nowMs: Double) {
        parentMode = mode
        guard mode != 0 else {
            parentRemainSec = 0
            parentEndAt = nil
            parentStateText = "空闲（机器人上没有监护记录）"
            return
        }
        let durationMs = mode == 1 ? limitMs : lockMs
        // 两边用同一个钟：mode_start_time 是机器人写的，now 也用机器人的。
        // 拿不到机器人时钟才退回手机时钟（这时才会出现偏差）。
        let now = nowMs > 0 ? nowMs : Date().timeIntervalSince1970 * 1000
        var remain = startMs + durationMs - now
        // 机器人写的是"服务器时间"，和手机时钟可能有偏差。
        // 偏到"还没开始"就按满额算，偏到负数就按到点算，不让界面出现负数或几十小时。
        if remain > durationMs { remain = durationMs }
        if remain < 0 { remain = 0 }
        parentRemainSec = Int(remain / 1000)
        parentEndAt = Date().addingTimeInterval(remain / 1000)
        if remain <= 0 {
            parentStateText = "\(mode == 1 ? "儿童模式" : "锁定模式") · 已到点，等机器人下一次刷新"
            return
        }
        let tail = mode == 2
            ? "（约 \(Self.clockText(parentEndAt!)) 自动解除）"
            : ""
        parentStateText = "\(mode == 1 ? "儿童模式" : "锁定模式") · 剩 \(Self.mmss(parentRemainSec))\(tail)"
    }

    private static func intValue(_ any: Any?) -> Int {
        if let n = any as? Int { return n }
        if let n = any as? Double { return Int(n) }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String, let n = Int(s) { return n }
        return 0
    }

    private static func doubleValue(_ any: Any?) -> Double {
        if let n = any as? Double { return n }
        if let n = any as? Int { return Double(n) }
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String, let n = Double(s) { return n }
        return 0
    }

    static func mmss(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    static func clockText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    // MARK: 技能页 · 总停止

    /// 一键停掉所有动作并把机器人拉回大眼睛（官方桌面）。
    /// 走 8765 `/home`：它内部会强制回 `RobotModeActivity`，并清掉应用保护窗与表情让位。
    @discardableResult
    func stopAll() async -> String {
        guard let api else { return "还没连上机器人 8765" }
        do {
            let r = try await api.get("/home")
            let msg = r["msg"] as? String ?? "好，回来了。"
            lastSkillSay = msg
            return msg
        } catch {
            return "没成功：\(error.localizedDescription)"
        }
    }

    // MARK: 首页 · 收场

    /// 【2026-12-11 17:30】首页「收场」：把还在进行的事情一次性收干净。
    /// 先停音乐（`/mstop`），再回官方桌面（`/home` 会强制回 RobotModeActivity、
    /// 清掉应用保护窗与表情让位）。两步都失败才算失败，任一步成功都算收场了。
    @discardableResult
    func settle() async -> String {
        guard let api else { return "还没连上机器人 8765" }
        var stoppedMusic = false
        if let r = try? await api.get("/mstop"), (r["ok"] as? Bool) != false {
            stoppedMusic = true
        }
        do {
            let r = try await api.get("/home")
            let msg = r["msg"] as? String ?? "好，回来了。"
            lastSkillSay = msg
            return stoppedMusic ? msg : "\(msg)（音乐可能还在响）"
        } catch {
            return stoppedMusic ? "音乐已停，但回表情没成功：\(error.localizedDescription)"
                                : "没成功：\(error.localizedDescription)"
        }
    }

    // 设备电源（重启/关机）不做：
    // 机器人的 root 通道 setprop debug.rootcmd 只有 shell 能触发，普通 app uid 被拒（实测 rc=1），
    // 官方推送指令表里也没有 poweroff/reboot。与其放两个点了没用的按钮，不如不做。

    // MARK: 互动页（0.6.34：灯效 / 表情 / 动作 / 状态 / 日报）

    @Published var playgroundMessage = ""
    @Published var dailyText = ""
    @Published var dailyLoading = false
    @Published var statusText = ""
    @Published var statusLoading = false

    @discardableResult
    func playgroundLight(fx: String, side: String = "both", color: String? = nil) async -> String {
        guard let api else { return "还没连上机器人 8765" }
        do {
            var q: [String: String] = ["fx": fx, "side": side]
            if let color, !color.isEmpty { q["color"] = color }
            let result = try await api.get("/lights", query: q)
            let ok = result["ok"] as? Bool ?? false
            let msg = result["msg"] as? String ?? (ok ? "好了" : "没成功")
            playgroundMessage = msg
            return msg
        } catch {
            playgroundMessage = "没成功：\(error.localizedDescription)"
            return playgroundMessage
        }
    }

    @discardableResult
    func playgroundFace(_ face: String) async -> String {
        guard let api else { return "还没连上机器人 8765" }
        do {
            let result = try await api.post("/face", form: ["face": face])
            let ok = result["ok"] as? Bool ?? false
            let msg = ok ? "表情已切换：\(face)" : (result["msg"] as? String ?? "没成功")
            playgroundMessage = msg
            return msg
        } catch {
            playgroundMessage = "没成功：\(error.localizedDescription)"
            return playgroundMessage
        }
    }

    @discardableResult
    func playgroundAction(_ name: String) async -> String {
        guard let api else { return "还没连上机器人 8765" }
        do {
            let result = try await api.get("/action", query: ["name": name])
            let ok = result["ok"] as? Bool ?? false
            let say = result["say"] as? String ?? ""
            let msg = ok ? (name == "stop" ? "已发送停止动作" : "动作已下发（\(name)）") : "没成功：\(say.isEmpty ? "机器人没接住" : say)"
            playgroundMessage = msg
            return msg
        } catch {
            playgroundMessage = "没成功：\(error.localizedDescription)"
            return playgroundMessage
        }
    }

    func refreshRobotStatus() async {
        guard let api else {
            statusText = "还没连上机器人 8765"
            return
        }
        statusLoading = true
        defer { statusLoading = false }
        do {
            let result = try await api.get("/robotstatus")
            let battery = result["battery"] as? String ?? ""
            let motion = result["motion"] as? String ?? ""
            let text = [battery, motion].filter { !$0.isEmpty }.joined(separator: "\n")
            statusText = text.isEmpty ? "机器人没返回状态" : text
        } catch {
            statusText = "读取失败：\(error.localizedDescription)"
        }
    }

    func refreshDaily() async {
        guard let api else {
            dailyText = "还没连上机器人 8765"
            return
        }
        dailyLoading = true
        defer { dailyLoading = false }
        do {
            let result = try await api.get("/daily")
            let text = result["text"] as? String ?? ""
            dailyText = text.isEmpty ? "今天还没有对话记录" : text
        } catch {
            dailyText = "生成失败：\(error.localizedDescription)"
        }
    }

    // MARK: 互动页 · 视觉（量身高 / 看表情 / 看手势）

    @discardableResult
    func playgroundVision(_ op: String) async -> String {
        guard let api else { return "还没连上机器人 8765" }
        do {
            let result = try await api.get("/vision", query: ["op": op])
            let ok = result["ok"] as? Bool ?? false
            var lines: [String] = []
            let msg = result["msg"] as? String ?? ""
            if !msg.isEmpty { lines.append(msg) }
            if op == "height", let h = result["height"] as? String, let v = Double(h) {
                if msg.isEmpty {
                    let cm = v < 3 ? v * 100 : v
                    lines.append("量到的身高约 \(Int(cm.rounded())) 厘米")
                }
            } else if op == "face" {
                let items = result["items"] as? [[String: Any]] ?? []
                for (i, it) in items.enumerated() {
                    let em = String(describing: it["emotion"] ?? "-")
                    let gz = it["gaze"] as? String ?? "-"
                    let hc = String(describing: it["headPoseConf"] ?? "-")
                    let cand = it["candidate"] as? Bool ?? false
                    lines.append("第\(i + 1)张脸：情绪值 \(em)，凝视 \(gz)，头姿置信 \(hc)" + (cand ? "（候选）" : ""))
                }
            } else if op == "gesture" {
                if let hv = result["hasValue"] as? Bool, hv {
                    let px = String(describing: result["px"] ?? "-")
                    let py = String(describing: result["py"] ?? "-")
                    let pz = String(describing: result["pz"] ?? "-")
                    lines.append("三维点 x=\(px) y=\(py) z=\(pz)")
                }
            }
            if lines.isEmpty { lines.append(ok ? "完成" : "没成功") }
            playgroundMessage = lines.joined(separator: "\n")
            return playgroundMessage
        } catch {
            playgroundMessage = "没成功：\(error.localizedDescription)"
            return playgroundMessage
        }
    }

    // MARK: 家人人脸库（官方本地 .faceData，不上云）

    @Published var faceList: [FamilyFaceItem] = []
    @Published var faceListMessage = ""
    @Published var faceListLoading = false
    @Published var faceEnrollState = ""
    @Published var faceEnrollRunning = false

    func refreshFaceList() async {
        guard let api else {
            faceListMessage = "还没连上机器人 8765"
            return
        }
        faceListLoading = true
        defer { faceListLoading = false }
        do {
            let result = try await api.get("/vface/list", query: ["refresh": "1"])
            let raw = result["items"] as? [[String: Any]] ?? []
            faceList = raw.compactMap { item in
                guard let id = item["id"] as? String else { return nil }
                let value = item["value"] as? Int ?? 0
                return FamilyFaceItem(id: id, value: value)
            }
            faceListMessage = result["msg"] as? String ?? ""
        } catch {
            faceListMessage = "读取失败：\(error.localizedDescription)"
        }
    }

    @discardableResult
    func enrollFace(_ name: String) async -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            faceEnrollState = "先填称呼（如 甜馨 / 爸爸 / 妈妈）"
            return faceEnrollState
        }
        guard let api else { return "还没连上机器人 8765" }
        do {
            let result = try await api.get("/vface/enroll", query: ["name": trimmed, "mode": "nopose"])
            let ok = result["ok"] as? Bool ?? false
            let msg = result["msg"] as? String ?? (ok ? "已开始录入" : "开始失败")
            faceEnrollState = msg
            if ok { faceEnrollRunning = true }
            return msg
        } catch {
            faceEnrollState = "开始失败：\(error.localizedDescription)"
            return faceEnrollState
        }
    }

    func refreshFaceStat() async {
        guard let api else { return }
        do {
            let result = try await api.get("/vface/stat")
            let name = result["name"] as? String ?? ""
            let enrolling = result["enrolling"] as? Bool ?? false
            let progress = result["progress"] as? Double ?? 0
            let finished = result["finished"] as? Bool ?? false
            let error = result["error"] as? String ?? ""
            faceEnrollRunning = enrolling
            let pct = Int((progress <= 1.0 ? progress * 100 : progress).rounded())
            var parts: [String] = []
            if !name.isEmpty { parts.append("「\(name)」") }
            parts.append(enrolling ? "录入中 \(pct)%" : (finished ? "已结束（\(pct)%）" : "空闲"))
            if !error.isEmpty { parts.append("错误：\(error)") }
            faceEnrollState = parts.joined(separator: " · ")
        } catch {
            faceEnrollState = "读进度失败：\(error.localizedDescription)"
        }
    }

    @discardableResult
    func deleteFace(_ id: String) async -> String {
        guard let api else { return "还没连上机器人 8765" }
        do {
            let result = try await api.get("/vface/delete", query: ["id": id])
            let ok = result["ok"] as? Bool ?? false
            let msg = result["msg"] as? String ?? (ok ? "已发送删除" : "删除失败")
            faceListMessage = msg
            await refreshFaceList()
            return msg
        } catch {
            faceListMessage = "删除失败：\(error.localizedDescription)"
            return faceListMessage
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
