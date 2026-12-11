import Foundation
import SwiftUI
import UIKit
import WebRTC

/// 建图会话：把「8765 起会话 → 9256 连机器人 → WebRTC 握手 → SLAM user 收发」粘在一起。
///
/// 官方建图的链路和看家**方向相反**：
/// - 看家：手机发 offer、机器人 answer（`HomecamMediaSession` 默认角色）
/// - 建图：机器人发 offer、手机 answer 并紧跟 cusid（`startAsSlamClient`）
///
/// 实测依据见 `2026-12-11-建图链路与语音机制.md`。
@MainActor
final class SlamService: ObservableObject {

    enum Stage: Equatable {
        case idle
        case starting        // 正在调 /slamhost
        case connecting      // TCP 连 9256
        case handshaking     // WebRTC 协商
        case ready           // 通道已开，可以操作
        case failed(String)

        var text: String {
            switch self {
            case .idle: return "未开始"
            case .starting: return "正在启动建图会话…"
            case .connecting: return "连接机器人…"
            case .handshaking: return "握手中…"
            case .ready: return "已就绪"
            case .failed(let why): return "失败：\(why)"
            }
        }

        var isBusy: Bool {
            switch self {
            case .starting, .connecting, .handshaking: return true
            default: return false
            }
        }
    }

    struct Pose: Equatable {
        var x: Double = 0
        var y: Double = 0
        var theta: Double = 0
        var scale: Double = 20
        var valid = false
    }

    @Published private(set) var stage: Stage = .idle
    @Published private(set) var pose = Pose()
    @Published private(set) var mapImage: UIImage?
    @Published private(set) var battery: Int?
    @Published private(set) var logText = ""
    @Published var lastMessage = ""
    /// 扫描/遥控进行中（用于 UI 文案）
    @Published private(set) var scanning = false

    private var link: SlamLink?
    private var session: HomecamMediaSession?
    private var api: RobotWebAPI?
    private var cusid = "LOCAL-CUSID-0001"
    private var mapImageBase64Bytes = 0

    var isReady: Bool { stage == .ready }

    // MARK: - 生命周期

    func start(host: String, port: Int, password: String) {
        guard stage == .idle || isFailed else { return }
        stage = .starting
        log("开始：host=\(host) port=\(port)")

        Task { [weak self] in
            guard let self else { return }
            // 1. 让机器人侧起建图会话（APK 的 /slamhost，内部 startActivity）
            let client = RobotWebAPI(host: host, port: port)
            self.api = client
            _ = try? await client.login(password: password)
            do {
                let r = try await client.post("/slamhost", form: ["cusid": self.cusid])
                let ok = r["ok"] as? Bool ?? false
                if !ok {
                    let msg = r["msg"] as? String ?? "机器人没接住"
                    self.fail("启动会话失败：\(msg)")
                    return
                }
                if let got = r["cusid"] as? String, !got.isEmpty { self.cusid = got }
                self.log("会话已启动，cusid=\(self.cusid)")
            } catch {
                self.fail("启动会话失败：\(error.localizedDescription)")
                return
            }

            // 2. 连 9256，等机器人发 offer
            self.stage = .connecting
            let link = SlamLink()
            self.link = link
            // 这两个回调来自后台队列，必须切回主线程再碰 @Published。
            link.onLog = { [weak self] text in
                Task { @MainActor in self?.log(text) }
            }
            link.onState = { [weak self] st in
                Task { @MainActor in self?.handleLinkState(st) }
            }

            // 建图必须用纯通道策略：机器人 offer 里只有 `SLAM user` 数据段，
            // 我们这边多提音视频会让 answer 对不上。也不走 STUN（同一局域网直连）。
            let session = HomecamMediaSession(strategy: .slam, useStun: false)
            self.session = session
            session.onLog = { [weak self] text in
                Task { @MainActor in self?.log(text) }
            }
            session.onStatus = { [weak self] text in
                Task { @MainActor in self?.handleDataText(text) }
            }
            session.onFailure = { [weak self] why in
                Task { @MainActor in self?.fail(why) }
            }
            session.onDataChannelOpen = { [weak self] open in
                guard open else { return }
                Task { @MainActor in
                    guard let self else { return }
                    self.stage = .ready
                    self.log("数据通道已开，可以开始扫描")
                }
            }
            session.onVideoTrack = { _ in }

            // 信令出站 → TCP；信令入站 ← TCP
            session.onSend = { [weak link] line in link?.send(line) }
            link.onLine = { [weak session] line in session?.receive(line) }

            session.startAsSlamClient(cusid: self.cusid)
            link.connect(host: host, port: 9256)
        }
    }

    /// 结束建图：先让机器人退到桌面（温和收尾），再断开本地。
    func stop() {
        log("结束建图")
        session?.close()
        session = nil
        link?.close()
        link = nil
        stage = .idle
        scanning = false
        Task { [weak self] in
            guard let api = self?.api else { return }
            _ = try? await api.post("/slamstop", form: [:])
        }
    }

    // MARK: - 手势（对应官方方向盘）

    /// 按住走。官方是 down/up 成对：down 发一条、up 立刻 CANCEL。
    func hold(_ dir: String, down: Bool) {
        guard isReady else { return }
        scanning = true
        session?.sendCommand("body_\(dir)_event_\(down ? "down" : "up")")
        log("\(dir) \(down ? "按住" : "松开")")
    }

    /// 打一个点（官方 `body_..._event_up` 之后的那一步）。
    func markPoint() {
        guard isReady else { return }
        session?.sendCommand("slam_event_down")
        lastMessage = "已打点"
        log("打点")
    }

    /// 新房间/子图。
    func newRoom() {
        guard isReady else { return }
        session?.sendCommand("slam_create_new_map")
        lastMessage = "已新建房间"
        log("新房间")
    }

    // MARK: - 内部

    private var isFailed: Bool {
        if case .failed = stage { return true }
        return false
    }

    private func handleLinkState(_ st: SlamLink.State) {
        switch st {
        case .connecting:
            if stage == .starting { stage = .connecting }
        case .ready:
            if stage == .connecting { stage = .handshaking }
        case .failed(let why):
            if stage != .ready { fail(why) }
        case .idle:
            break
        }
    }

    /// SLAM user 通道上的所有文本都从这里过：心跳、位姿 JSON、base64 PNG、错误码。
    private func handleDataText(_ text: String) {
        if text == "heartbeat" {
            session?.sendCommand("heartbeat_success")
            return
        }
        if text.hasPrefix("ERROR_") {
            lastMessage = text
            log("机器人报错 \(text)")
            if text.contains("UNPLUG_AC") {
                fail("机器人还插着电，建图要求拔电离开充电座")
            }
            return
        }
        if text.hasPrefix("{"), text.contains("current_position_x") {
            parsePose(text)
            return
        }
        if text.hasPrefix("iVBOR") || (text.count > 4096 && text.hasSuffix("=")) {
            decodeMap(text)
            return
        }
        // 其余是能力探测/状态，记一行就够，别刷屏
        if text.count < 80 { log("DC ← \(text)") }
    }

    private func parsePose(_ json: String) {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        var p = Pose()
        p.x = obj["current_position_x"] as? Double ?? p.x
        p.y = obj["current_position_y"] as? Double ?? p.y
        p.theta = obj["current_position_theta"] as? Double ?? p.theta
        p.scale = obj["scale_from_meter_to_pixel"] as? Double ?? 20
        p.valid = true
        pose = p
    }

    private func decodeMap(_ base64: String) {
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
              let image = UIImage(data: data) else {
            log("地图 base64 解不开（\(base64.count) 字符）")
            return
        }
        mapImage = image
        mapImageBase64Bytes = data.count
        log("收到地图 \(image.size.width)x\(image.size.height)（\(data.count) 字节）")
    }

    private func fail(_ why: String) {
        stage = .failed(why)
        lastMessage = why
        log("失败：\(why)")
    }

    private func log(_ text: String) {
        let stamp = Self.formatter.string(from: Date())
        logText += "[\(stamp)] \(text)\n"
        if logText.count > 6000 { logText = String(logText.suffix(4000)) }
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}
