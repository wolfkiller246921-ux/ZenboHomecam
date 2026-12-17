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

    /// 一个打点。坐标是**米**（机器人原始值），角度是度；画到图上再乘 `pose.scale`。
    struct Waypoint: Identifiable, Equatable {
        let id = UUID()
        var x: Double
        var y: Double
        var theta: Double
        var index: Int
    }

    /// 一张子图（对应官方 `slamremote/a/b`）。
    /// 机器人先发 `sync_data_size:N` 给总数，再逐张发 `sync_data_from_zenbo:{json}` 按 `index` 落位。
    /// 注意：**不能**标 `Equatable` —— 成员里有 `UIImage?`，UIImage 不是 Equatable，合成就报错。
    struct Submap: Identifiable {
        /// 槽位号，`Submap::` 上报时和 `sid` / `uid` 一起用
        var index: Int
        var sid: Int = -1
        var uid: Int = -1
        /// 房间名，用户命名后才有
        var keyword: String = ""
        /// 这张图朝哪个方向的标注值（弧度），官方默认 π/2
        var orientation: Double = .pi / 2
        /// 机器人推的 base64 PNG。**可能为 nil** —— 12-01 真机抓包时机器人侧 `bitmap2Base64String` 抛 NPE
        var image: UIImage?
        var id: Int { index }
    }

    @Published private(set) var stage: Stage = .idle
    @Published private(set) var pose = Pose()
    @Published private(set) var mapImage: UIImage?
    @Published private(set) var battery: Int?
    @Published private(set) var logText = ""
    @Published var lastMessage = ""
    /// 扫描/遥控进行中（用于 UI 文案）
    @Published private(set) var scanning = false
    /// 已打的点，按编号顺序；第一个点是起点。
    @Published private(set) var waypoints: [Waypoint] = []
    /// 【2026-12-17】扫描轨迹点（官方 `ah`）。机器人 `sync_wfk_scan_position_from_zenbo`
    /// 全量推过来的，以及 `isScanOrUpdate == true` 时补的点。
    /// ⚠️ 跟「打点」`waypoints`（官方 `ag`）是**两套**——12-17 实测机器人扫描完只发这条 wfk，不发 `sync_scan_position_*`。
    @Published private(set) var scanTrack: [Waypoint] = []
    @Published private(set) var charging = false
    @Published private(set) var batteryLow = false
    @Published private(set) var compassOn = false
    /// 机器人同步过来的子图（先 `sync_data_size` 建槽，再逐张 `sync_data_from_zenbo` 填）
    @Published private(set) var submaps: [Submap] = []
    /// 前方障碍距离（米）。机器人只在**按方向键期间**推（`isStartDetectDistance`），
    /// 松手就清零。官方阈值：≤0.35 危险 / 0.35~0.6 靠近 / >0.6 安全。
    @Published private(set) var obstacleDistance: Double?
    /// 机器人推过来的摄像头画面（官方建图第一层就是它）。
    /// 会话是 `didAdd stream` → `attach(video:)` 这条路径给的，Plan B 语义下一个 stream 里最多一条。
    @Published private(set) var videoTrack: RTCVideoTrack?

    /// 建图过程中的阻断性提示。对应官方那几类弹窗（文案直接抄官方中文资源）。
    struct SlamAlert: Identifiable {
        let id = UUID()
        var title: String
        var message: String
        /// 点「知道了」要回给机器人的消警命令；nil 表示只提示、不回。
        /// 官方三类可消：`ERROR_KIDNAP_DISMISS` / `ERROR_UNPLUG_AC_DISMISS` / `INSUFFICIENT_STORAGE_DISMISS`。
        var dismissCommand: String?
    }

    /// `/slamhasmap` 的返回。
    /// `hasMap` 以**两个房间库**为准；图目录里的历史残留单独算 `staleOnly`（不算有图）。
    struct HasMapInfo: Identifiable {
        let id = UUID()
        var hasMap: Bool
        var staleOnly: Bool
        var labelCount: Int
        var planningCount: Int
        var files: Int
        var bytes: Int64
        var note: String
    }

    /// 标注完成后的自检结果。
    /// 搬回家自己调试时，这是唯一能确认「房间名真的进库了、`goTo("客厅")` 才可能成功」的手段，
    /// 不用再让人盯着机器人日志。
    struct RoomCheck: Equatable {
        var count: Int
        var names: [String]
        var planCount: Int
    }

    @Published var activeAlert: SlamAlert?
    /// 原地转圈阶段的扫描进度 0…1（机器人推 `isUpdateKeyFrameProgress`）
    @Published private(set) var scanProgress: Double?
    /// 罗盘转盘上人工标注的朝向（度）。等保存流程做进来后作为子图 `orientation` 上报。
    @Published var compassAngle: Double = 0

    /// 【2026-12-17】保存流程阶段。官方顺序（12-17 安卓实测 13:43）：
    /// ① 输入名字确定 → 发 `Submap_Sync::`（只写库，不结束会话）
    /// ② 「所有地图 → 全部完成」→ 发 `Submap::`（每 1.5 秒重发）
    /// ③ 机器人回 `hangup_via_caller` = 成功（否则 4 秒后放弃）
    enum SavePhase: Equatable {
        case idle
        case namesSynced    // 已发 Submap_Sync
        case committing     // 已发 Submap::，等 hangup_via_caller
        case done           // 收到 hangup_via_caller：地图建立完成
    }
    @Published private(set) var savePhase: SavePhase = .idle

    /// 与上一个打点的直线距离（米）。位姿还没到手时返回 nil。
    var distanceFromLastWaypoint: Double? {
        guard let last = waypoints.last, pose.valid else { return nil }
        let dx = pose.x - last.x
        let dy = pose.y - last.y
        return (dx * dx + dy * dy).squareRoot()
    }

    private var link: SlamLink?
    private var session: HomecamMediaSession?
    private var api: RobotWebAPI?
    private var cusid = "LOCAL-CUSID-0001"
    private var mapImageBase64Bytes = 0
    /// 启动流程的句柄。`stop()` 必须取消它 —— 否则那个 Task 会继续往下跑，
    /// 把刚置成 `.idle` 的状态又改回 `.connecting` 并重新连 9256。
    private var startTask: Task<Void, Never>?
    /// 【2026-12-17】`Submap::` 的重发任务（官方 CountDownTimer(3000,1500)）。stop() 里要取消。
    private var saveResendTask: Task<Void, Never>?

    var isReady: Bool { stage == .ready }

    // MARK: - 生命周期

    /// 点「开始建图」前先问机器人：这一下会不会清掉已有地图。
    ///
    /// 官方 `CalleeActivity` 一 onCreate 就清图目录，**没有回收站**，所以必须先问。
    /// 走 APK 的 `GET /slamhasmap`（纯只读，不建图、不清库）。
    /// 返回 nil 表示探测失败——按"没有图"继续，但会记一行日志。
    func probeHasMap(host: String, port: Int, password: String) async -> HasMapInfo? {
        let client = RobotWebAPI(host: host, port: port)
        _ = try? await client.login(password: password)
        guard let r = try? await client.get("/slamhasmap") else {
            log("探测 /slamhasmap 失败（按无图继续）")
            return nil
        }
        guard (r["ok"] as? Bool) == true else {
            log("探测 /slamhasmap 返回 ok=false（按无图继续）")
            return nil
        }
        let info = HasMapInfo(
            hasMap: r["hasMap"] as? Bool ?? false,
            staleOnly: r["staleOnly"] as? Bool ?? false,
            labelCount: (r["labelCount"] as? NSNumber)?.intValue ?? 0,
            planningCount: (r["planningCount"] as? NSNumber)?.intValue ?? 0,
            files: (r["files"] as? NSNumber)?.intValue ?? 0,
            bytes: (r["bytes"] as? NSNumber)?.int64Value ?? 0,
            note: r["note"] as? String ?? ""
        )
        let tail = info.staleOnly ? "（只有 \(info.files) 个残留文件，无房间记录）" : ""
        log("探测结果：hasMap=\(info.hasMap) 标注库=\(info.labelCount) 规划库=\(info.planningCount)\(tail)")
        return info
    }

    /// 读机器人上的房间（走框架 AIDL，不是 content provider —— provider 有调用方白名单）。
    /// 房间名是 `RoomInfo.keyword`。
    /// 与 `probeHasMap` 不同，这里**不要求**先起建图会话，随时可查。
    func checkRooms(host: String, port: Int, password: String) async -> RoomCheck? {
        let client = RobotWebAPI(host: host, port: port)
        _ = try? await client.login(password: password)
        guard let r = try? await client.get("/apirooms"), (r["ok"] as? Bool) == true else {
            log("读房间失败：/apirooms 无响应或 ok=false")
            return nil
        }
        var names: [String] = []
        if let rows = r["rooms"] as? [[String: Any]] {
            for row in rows {
                let raw = (row["keyword"] as? String) ?? (row["name"] as? String) ?? ""
                let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                names.append(name.isEmpty ? "（无名）" : name)
            }
        }
        let count = (r["count"] as? NSNumber)?.intValue ?? names.count
        var plan = 0
        if let h = try? await client.get("/slamhasmap") {
            plan = (h["planningCount"] as? NSNumber)?.intValue ?? 0
        }
        let list = names.isEmpty ? "" : "（\(names.joined(separator: "、"))）"
        log("房间检查：标注库 \(count) 个、规划库 \(plan) 个\(list)")
        return RoomCheck(count: count, names: names, planCount: plan)
    }

    /// 把「标注库」同步进「规划库」—— `goTo(房间名)` 读的是规划库。
    /// 时机：机器人在标注界面点完「确认完成并储存标记」之后。
    func syncRooms(host: String, port: Int, password: String) async -> RoomCheck? {
        let client = RobotWebAPI(host: host, port: port)
        _ = try? await client.login(password: password)
        if let r = try? await client.post("/maprescan", form: [:]) {
            let ok = (r["ok"] as? Bool) == true
            let detail = (r["msg"] as? String) ?? ""
            log(ok ? "同步标注 → 规划库：已触发" : "同步标注 → 规划库：失败 \(detail)")
        } else {
            log("同步标注 → 规划库：请求失败")
        }
        return await checkRooms(host: host, port: port, password: password)
    }

    func start(host: String, port: Int, password: String) {
        guard stage == .idle || isFailed else { return }
        startTask?.cancel()
        stage = .starting
        waypoints.removeAll()
        submaps.removeAll()
        mapImage = nil
        pose = Pose()
        charging = false
        batteryLow = false
        compassOn = false
        log("开始：host=\(host) port=\(port)")

        startTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            // 1. 让机器人侧起建图会话（APK 的 /slamhost，内部 startActivity）
            let client = RobotWebAPI(host: host, port: port)
            self.api = client
            _ = try? await client.login(password: password)
            guard !Task.isCancelled else { return }
            do {
                let r = try await client.post("/slamhost", form: ["cusid": self.cusid])
                guard !Task.isCancelled else { return }
                let ok = r["ok"] as? Bool ?? false
                if !ok {
                    let msg = r["msg"] as? String ?? "机器人没接住"
                    self.fail("启动会话失败：\(msg)")
                    return
                }
                if let got = r["cusid"] as? String, !got.isEmpty { self.cusid = got }
                self.log("会话已启动，cusid=\(self.cusid)")
            } catch {
                guard !Task.isCancelled else { return }
                self.fail("启动会话失败：\(error.localizedDescription)")
                return
            }

            // 2. 连 9256，等机器人发 offer
            guard !Task.isCancelled else { return }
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
                    // 机器人侧 `CallerControlFragment.java:509` 在等这条：收到才判断是不是
                    // 首次连接，然后回 `slam_first_connect`（新图）或 `slam_restore_file`（续图）。
                    // 不发这条，机器人会一直停在「等手机就位」，图不出来。
                    self.session?.sendCommand("slam_restore_enable")
                    self.log("数据通道已开，已请求复原/新建")
                }
            }
            // 官方建图第一层就是机器人摄像头画面（`CalleeActivity` 里 10 处
            // `setWebRTCCameraEnable(true)`，手机端 `CalleeControlFragment:261`
            // 也是 `setRemoteVisible(true)`）。原来这里是个空闭包，等于收下就扔。
            session.onVideoTrack = { [weak self] track in
                Task { @MainActor in
                    guard let self else { return }
                    self.videoTrack = track
                    self.log(track == nil ? "视频轨断开（打点时会短暂关一次摄像头）" : "已接到机器人视频轨")
                }
            }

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
        // 先取消启动流程：否则那个 Task 可能正停在某个 await 后面，
        // 醒来后把 stage 又改回 .connecting、重新连 9256。
        startTask?.cancel()
        startTask = nil
        // 先把状态落下，再关链路：否则 `link.close()` 触发的 `.idle` 会被
        // 上面的断线判断误判成“意外断开”。
        stage = .idle
        saveResendTask?.cancel()
        saveResendTask = nil
        savePhase = .idle
        session?.close()
        session = nil
        link?.close()
        link = nil
        scanning = false
        waypoints.removeAll()
        scanTrack.removeAll()
        submaps.removeAll()
        mapImage = nil
        videoTrack = nil
        activeAlert = nil
        scanProgress = nil
        compassAngle = 0
        pose = Pose()
        Task { [weak self] in
            guard let api = self?.api else { return }
            _ = try? await api.post("/slamstop", form: [:])
        }
    }

    // MARK: - 手势（对应官方方向盘）

    /// 按住走。前进是特例：机器人侧常量表根本没有 `body_forward_event_*`，
    /// 原厂 App 前进走的是
    /// `data_channel_message_remote_body_move_forward` / `..._up_move_forward`
    /// （`com.asus.robot.slamhost.Constants`，App 侧在 `CalleeControlFragment.java:1099/1107`）。
    /// 左 / 右 / 后退才是 `body_left_event_down` 这种标准写法。
    func hold(_ dir: String, down: Bool) {
        guard isReady else { return }
        let cmd: String
        if dir == "forward" {
            cmd = down ? "data_channel_message_remote_body_move_forward"
                       : "data_channel_message_remote_body_up_move_forward"
        } else {
            cmd = "body_\(dir)_event_\(down ? "down" : "up")"
        }
        session?.sendCommand(cmd)
        // 松手后机器人停止测距，本地也把障碍条清掉（否则会停在最后一格不走）。
        if !down { obstacleDistance = nil }
        log("\(dir) \(down ? "按住" : "松开")")
    }

    /// 扫描打点。官方的「扫描」键和打点是**同一个动作**（`slam_event_down`：
    /// 停一下、关摄像头、抓关键帧），界面上只有一个键，这里保持一致。
    /// 同时把当前位置记进 `waypoints`，用来画点和算「与上一点距离」。
    func scan() {
        guard isReady else { return }
        session?.sendCommand("slam_event_down")
        if pose.valid {
            waypoints.append(Waypoint(x: pose.x, y: pose.y, theta: pose.theta,
                                      index: waypoints.count + 1))
        }
        lastMessage = "已打点"
        log("扫描打点 #\(waypoints.count)")
    }

    /// 【2026-12-17】保存第 1 步：把名字同步给机器人（官方 `Submap_Sync::`，官方 2118 行；12-17 13:43:06 实测）。
    ///
    /// 官方顺序是**两步**（12-17 安卓实测）：
    ///   ① 输名字确定 → `Submap_Sync::[{sid,uid,keyword,orientation}]` 只写库，**不结束会话**
    ///   ② 「所有地图 → 全部完成」→ `Submap::[…]` → 机器人回 `hangup_via_caller` 才算成功
    /// 原来这里一步直接发 `Submap::`，现在拆开。
    @discardableResult
    func syncSubmapNames(keyword: String) -> String {
        guard isReady else { return "会话没就绪，先连上再保存" }
        let name = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "名字不能为空" }
        guard let json = submapJSON(keyword: name) else {
            return "机器人还没同步子图编号（先走两步再保存）"
        }
        session?.sendCommand("Submap_Sync::" + json)
        savePhase = .namesSynced
        log("命名同步：已发 Submap_Sync（\(name)）")
        return "名字已同步（\(name)）。下一步到「所有地图」点「全部完成」。"
    }

    /// 【2026-12-17】保存第 2 步：全部完成 → 发 `Submap::`（官方 2184 行），
    /// 按官方节奏 `CountDownTimer(3000,1500)` 约每 1.5 秒重发，直到机器人回 `hangup_via_caller`（官方 1488 行）。
    /// 官方 4 秒没回执就放弃；这里不硬性放弃，只在日志里提示，由用户决定。
    @discardableResult
    func commitMap(keyword: String) -> String {
        guard isReady else { return "会话没就绪，先连上再保存" }
        let name = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "名字不能为空" }
        guard let json = submapJSON(keyword: name) else {
            return "机器人还没同步子图编号（先走两步再保存）"
        }
        let line = "Submap::" + json
        savePhase = .committing
        session?.sendCommand(line)
        log("保存：已发 Submap::（\(name)）")
        saveResendTask?.cancel()
        saveResendTask = Task { [weak self] in
            for _ in 0..<2 {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self, !Task.isCancelled, self.isReady, self.savePhase == .committing else { return }
                self.session?.sendCommand(line)
                self.log("保存：重发 Submap::")
            }
        }
        return "已发送保存请求（\(name)），等机器人回执…"
    }

    /// `Submap_Sync::` / `Submap::` 共用的负载：`[{sid,uid,keyword,orientation}]`
    /// （官方 `b/e.java` 就这四个字段，没有 index/bitmap）。
    private func submapJSON(keyword: String) -> String? {
        let rows = submaps.filter { $0.sid >= 0 && $0.uid >= 0 }
        guard !rows.isEmpty else { return nil }
        let payload: [[String: Any]] = rows.map { sm in
            [
                "sid": sm.sid,
                "uid": sm.uid,
                "keyword": keyword,
                "orientation": Self.officialOrientation(compassAngle),
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return json
    }

    /// 度 → 官方那个弧度值：`((360 - (度 - 90)) % 360) / 360 * 2π`
    /// 出自 `MapDisplayActivity.G()`；我们罗盘默认 0°，算出来正好是 π/2，和官方默认一致。
    static func officialOrientation(_ deg: Double) -> Double {
        var d = (360 - (deg - 90)).truncatingRemainder(dividingBy: 360)
        if d < 0 { d += 360 }
        return d / 360 * 2 * .pi
    }

    /// 新房间/子图。
    func newRoom() {
        guard isReady else { return }
        session?.sendCommand("slam_create_new_map")
        lastMessage = "已新建房间"
        log("新房间")
    }

    /// 关掉当前提示。有消警命令就回给机器人 —— 官方三类错误都要回，否则机器人那边一直挂着那条警。
    func dismissAlert() {
        if let cmd = activeAlert?.dismissCommand {
            session?.sendCommand(cmd)
            log("已回消警命令 \(cmd)")
        }
        activeAlert = nil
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
            // 【2026-12-14】TCP 被对端关掉时 SlamLink 落 `.idle`。
            // 以前这里直接 break，界面就永远停在「已就绪」，看着像还连着。
            // 12-14 11:32:41 那次（疑似手机自动锁屏被系统掐断）就是这样骗了人一分钟。
            if stage == .ready {
                fail("与机器人的连接断开了（机器人侧会话可能已结束）")
            }
        }
    }

    /// SLAM user 通道上的所有文本都从这里过：
    /// 心跳 / 位姿 JSON / 子图同步 / 打点同步 / 错误码。
    /// ★ 地图同步是**四步握手**（`slamremote/DirectControlFragment:560-640`）：
    ///   ① 机器人 `sync_data_size:N`
    ///   ② 手机回 `sync_data_size_success`  ← 不回这条，机器人一张图都不发
    ///   ③ 机器人逐张 `sync_data_from_zenbo:{sid,uid,index,keyword,bitmap,orientation}`
    ///   ④ 机器人 `sync_scan_position_from_zenbo:[{"position x","position y","scale","index"}]`
    ///      （注意字段名**带空格**，见 `slamremote/b/c.java`）
    private func handleDataText(_ text: String) {
        if text == "heartbeat" {
            session?.sendCommand("heartbeat_success")
            return
        }

        // 下面这几条都是「机器人发来、手机原样回一条」的握手：
        // 官方 `CalleeControlFragment.java:397~418`。漏回任何一条，
        // 机器人那边就停在那一步不再往下走。
        switch text {
        case "heartbeat_check":
            // 连上后机器人先发这条确认「你能收心跳吗」，回 enable 才开始按 500ms 发。
            // 官方 `CalleeControlFragment.java:393`。
            session?.sendCommand("heartbeat_enable")
            log("回发心跳使能")
            return
        case "zenbo_battery_check":
            session?.sendCommand("zenbo_battery_enable")
            log("回发电量使能")
            return
        case "ERROR_CODE_MR1":
            // 名字带 ERROR_，但它是连上后的能力探测，不是故障。
            // 必须排在下面 hasPrefix("ERROR_") 之前，否则会被当成错误弹出来。
            session?.sendCommand("ERROR_CODE_MR1")
            log("回发 MR1 探测")
            return
        case "slam_restore_enable", "slam_first_connect", "slam_restore_file":
            session?.sendCommand(text)
            log("握手回发 \(text)")
            return
        case "compass_orientation_enable":
            compassOn = true
            log("指南针已启用")
            return
        // ---- 阻断性错误：文案全抄官方 `values-zh-rCN`，别自己编 ----
        case "ERROR_KIDNAP":
            activeAlert = SlamAlert(
                title: "扫描中断",
                message: "请将 Zenbo 放回原本的扫描点与方向，才能确保扫描地图的正确性",
                dismissCommand: "ERROR_KIDNAP_DISMISS")
            return
        case "ERROR_UNPLUG_AC", "ERROR_UNPLUG_POWER":
            activeAlert = SlamAlert(
                title: "无法执行扫描",
                message: "请协助 Zenbo 拔除电源，才能继续执行扫描地图",
                dismissCommand: "ERROR_UNPLUG_AC_DISMISS")
            return
        case "INSUFFICIENT_STORAGE", "ERROR_INSUFFICIENT_STORAGE":
            activeAlert = SlamAlert(
                title: "存储空间不足",
                message: "Zenbo 的存储空间不足以继续扫描，请问是否要保存目前的进度？",
                dismissCommand: "INSUFFICIENT_STORAGE_DISMISS")
            return
        case "STATE_SYSTEM_ERROR", "SYSTEM_ERROR", "robot_slam_error":
            activeAlert = SlamAlert(
                title: "无法执行扫描",
                message: "系统发生错误，将会清除所有数据并重新开始扫描",
                dismissCommand: nil)
            return
        case "robot_slam_reconnect", "network_unstable_reconnect":
            activeAlert = SlamAlert(
                title: "网络断线",
                message: "请确认手机与 Zenbo 端的网络连接状态",
                dismissCommand: nil)
            return
        case "hangup_via_caller":
            // 【2026-12-17】官方 `:508`：保存流程里收到它 = 机器人存完了（bg=true）→ 显示「地图建立完成」。
            if savePhase == .committing || savePhase == .namesSynced {
                savePhase = .done
                log("机器人回 hangup_via_caller：地图已存（地图建立完成）")
            } else {
                log("机器人要求挂断（hangup_via_caller）")
            }
            return
        case "status_battery_charging":
            charging = true
            return
        case "status_battery_low":
            batteryLow = true
            return
        default:
            break
        }

        // ---- 地图同步四步握手（缺了这三段，链路通了也永远不出地图）----
        if text.hasPrefix("sync_data_size:") {
            let raw = text.dropFirst("sync_data_size:".count).trimmingCharacters(in: .whitespaces)
            let n = Int(raw) ?? -1
            prepareSubmapSlots(n)
            // 到这一步说明原地转圈扫完了，进度框该收了
            scanProgress = nil
            // 必须回这条，机器人收到才继续发子图（`DirectControlFragment:586`）
            session?.sendCommand("sync_data_size_success")
            log("子图共 \(n) 张，已回应 sync_data_size_success")
            return
        }
        if text.hasPrefix("sync_data_from_zenbo:") {
            applySubmapJSON(String(text.dropFirst("sync_data_from_zenbo:".count)))
            return
        }
        if text.hasPrefix("sync_scan_position_from_zenbo:") {
            applyScanPositions(String(text.dropFirst("sync_scan_position_from_zenbo:".count)))
            return
        }
        // 【2026-12-17】扫描轨迹点全量推送。官方 `DirectControlFragment:668~682`：
        // 先清空 `ah` 再按同一套 `{"position x","position y","scale","index"}` 填回。
        // 12-17 实测：新扫一张图时机器人**只发这一条 wfk**，不会发 `sync_scan_position_*`。
        if text.hasPrefix("sync_wfk_scan_position_from_zenbo:") {
            applyScanTrack(String(text.dropFirst("sync_wfk_scan_position_from_zenbo:".count)))
            return
        }
        if text.hasPrefix("sync_no_position_from_zenbo:") {
            // 官方 `:645` 只是置「还没定位」标志并刷新，不影响流程
            log("机器人报：还没有定位（sync_no_position）")
            return
        }

        if text.hasPrefix("sync_zenbo_battery:") {
            let v = text.replacingOccurrences(of: "sync_zenbo_battery:", with: "")
            if let n = Int(v.trimmingCharacters(in: .whitespaces)) { battery = n }
            return
        }
        if text.hasPrefix("ERROR_") {
            // 走到这里的是没在上面单独处理的错误码（如 `ERROR_FAIL_BUILD_KEYFRAME`）。
            // 这些不阻断会话，官方也只是记一行 / 提示重试，所以不弹窗、不改 stage。
            lastMessage = text
            log("机器人报错 \(text)（可重试）")
            return
        }
        // 【2026-12-17】新子图建立：`{"isSubmapCreated":true,"sessionId":0,"submapKey":0}`
        // 官方 `:829~832`：把 sessionId / submapKey 记成新子图的 sid / uid。
        // ⚠️ 新扫的地图机器人**不会**发 `sync_data_from_zenbo`（12-17 实测 0 次），
        //    这个 sid/uid 是保存流程（`Submap_Sync::` / `Submap::`）唯一来源。
        if text.hasPrefix("{"), text.contains("isSubmapCreated") {
            handleSubmapCreated(text)
            return
        }
        // 扫描进度：`{"isUpdateKeyFrameProgress":true,"current_progress":i,"total_progress":n}`
        // 手机端算法：`(int)((current / total) * 100)`（`slamremote/DirectControlFragment:806`）
        if text.hasPrefix("{"), text.contains("isUpdateKeyFrameProgress") {
            parseScanProgress(text)
            return
        }
        if text.hasPrefix("{"), text.contains("current_position_x") {
            parsePose(text)
            return
        }
        // 障碍距离：`{"isStartDetectDistance":true,"current_distance":0.42}`
        // 机器人端攒 10 个样本取平均才推一次（`slamhost/DirectControlFragment:596-667`）
        if text.hasPrefix("{"), text.contains("current_distance") {
            parseObstacleDistance(text)
            return
        }
        // 地图是一条长 base64（官方 `utils/b.a(String)` 直接 Base64.decode + decodeByteArray，
        // 没有限定格式）。PNG 一定以 `iVBOR` 开头、JPEG 以 `/9j/` 开头，两种都收。
        if text.hasPrefix("iVBOR") || text.hasPrefix("/9j/") {
            decodeMap(text)
            return
        }
        if text.count > 4096, text.hasSuffix("=") {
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
        // 用 NSNumber 取值：JSONSerialization 给的是 NSNumber，
        // 坐标正好是整数时 `as? Double` 有匹配不上的风险，一失败位置点就永远不显示。
        if let n = obj["current_position_x"] as? NSNumber { p.x = n.doubleValue }
        if let n = obj["current_position_y"] as? NSNumber { p.y = n.doubleValue }
        if let n = obj["current_position_theta"] as? NSNumber { p.theta = n.doubleValue }
        if let n = obj["scale_from_meter_to_pixel"] as? NSNumber, n.doubleValue > 0 {
            p.scale = n.doubleValue
        }
        p.valid = true
        // 【2026-12-17】`isScanOrUpdate == true`：官方 `:731~760` 把这个点追加进 `ah`（扫描轨迹）
        // 并把「与上一点距离」清零。12-17 实测扫描收尾时机器人会推一条 true。
        if let flag = obj["isScanOrUpdate"] as? Bool, flag {
            scanTrack.append(Waypoint(x: p.x, y: p.y, theta: p.theta, index: scanTrack.count + 1))
        }
        pose = p
    }

    /// `{"isStartDetectDistance":true,"current_distance":0.42}`
    /// `isStartDetectDistance=false` 表示这次推送只是"停止测量"，此时把条清掉。
    private func parseObstacleDistance(_ json: String) {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let on = obj["isStartDetectDistance"] as? Bool, !on {
            obstacleDistance = nil
            return
        }
        guard let n = obj["current_distance"] as? NSNumber, n.doubleValue > 0 else { return }
        obstacleDistance = n.doubleValue
    }

    /// `{"isUpdateKeyFrameProgress":true,"current_progress":i,"total_progress":n}`
    private func parseScanProgress(_ json: String) {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        guard let cur = (obj["current_progress"] as? NSNumber)?.doubleValue,
              let tot = (obj["total_progress"] as? NSNumber)?.doubleValue, tot > 0 else { return }
        let p = min(max(cur / tot, 0), 1)
        scanProgress = p
        if p >= 1 { log("关键帧进度 100%") }
    }

    // MARK: - 子图 / 打点同步（官方 `slamremote/b/d.java`、`b/c.java`）

    /// ① 收到 `sync_data_size:N` 时按 N 建空槽，后面按 `index` 落位。
    private func prepareSubmapSlots(_ n: Int) {
        guard n >= 0 else {
            log("sync_data_size 解析不出数字，忽略")
            return
        }
        submaps = (0..<n).map { Submap(index: $0) }
        if n == 0 { mapImage = nil }
    }

    /// ③ 一张子图。`bitmap` 可能为 null（机器人侧 `bitmap2Base64String` 会 NPE），
    /// 所以**图空不算错**，只画打点就行。
    private func applySubmapJSON(_ json: String) {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            log("子图 JSON 解不开（\(json.count) 字符）")
            return
        }
        let index = (obj["index"] as? NSNumber)?.intValue ?? submaps.count
        var sm = Submap(index: index)
        if let n = obj["sid"] as? NSNumber { sm.sid = n.intValue }
        if let n = obj["uid"] as? NSNumber { sm.uid = n.intValue }
        if let s = obj["keyword"] as? String { sm.keyword = s }
        if let n = obj["orientation"] as? NSNumber { sm.orientation = n.doubleValue }
        if let b64 = obj["bitmap"] as? String, !b64.isEmpty {
            sm.image = decodeImage(b64)
        }
        if let at = submaps.firstIndex(where: { $0.index == index }) {
            submaps[at] = sm
        } else {
            submaps.append(sm)
        }
        // 界面目前还是"单图"视图，先用第一张有图的顶上
        if mapImage == nil, let img = sm.image { mapImage = img }
        let nameText = sm.keyword.isEmpty ? "(空)" : sm.keyword
        let imgText = sm.image == nil ? "无" : "有"
        log("子图 #\(index) sid=\(sm.sid) uid=\(sm.uid) 名=\(nameText) 图=\(imgText)")
    }

    /// ④ 打点数组。字段名是 `"position x"` / `"position y"`（中间有空格），不是 `position_x`。
    private func applyScanPositions(_ json: String) {
        guard let data = json.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            log("打点 JSON 解不开（\(json.count) 字符）")
            return
        }
        var pts: [Waypoint] = []
        for o in arr {
            guard let x = (o["position x"] as? NSNumber)?.doubleValue,
                  let y = (o["position y"] as? NSNumber)?.doubleValue else { continue }
            let i = (o["index"] as? NSNumber)?.intValue ?? (pts.count + 1)
            pts.append(Waypoint(x: x, y: y, theta: 0, index: i))
        }
        pts.sort { $0.index < $1.index }
        waypoints = pts
        log("同步到 \(pts.count) 个打点")
    }

    /// 【2026-12-17】`sync_wfk_scan_position_from_zenbo:[...]` —— 扫描轨迹全量。
    /// 官方 `:668~682`：**先清空** `ah`，再按同一套 `{"position x","position y","scale","index"}` 填回。
    /// 和 `applyScanPositions` 唯一的区别就是写 `scanTrack`（官方 `ah`）而不是 `waypoints`（官方 `ag`）。
    private func applyScanTrack(_ json: String) {
        guard let data = json.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            log("轨迹 JSON 解不开（\(json.count) 字符）")
            return
        }
        var pts: [Waypoint] = []
        for o in arr {
            guard let x = (o["position x"] as? NSNumber)?.doubleValue,
                  let y = (o["position y"] as? NSNumber)?.doubleValue else { continue }
            let i = (o["index"] as? NSNumber)?.intValue ?? (pts.count + 1)
            pts.append(Waypoint(x: x, y: y, theta: 0, index: i))
        }
        pts.sort { $0.index < $1.index }
        scanTrack = pts
        log("同步到 \(pts.count) 个轨迹点")
    }

    /// 【2026-12-17】`{"isSubmapCreated":true,"sessionId":0,"submapKey":0}`
    /// 官方 `:829~832`：把 `sessionId` 记进 `ac`、`submapKey` 记进 `ad`。
    /// 新扫一张图时机器人不发 `sync_data_from_zenbo`，这里是 sid/uid 的唯一来源。
    private func handleSubmapCreated(_ json: String) {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let sid = (obj["sessionId"] as? NSNumber)?.intValue ?? 0
        let uid = (obj["submapKey"] as? NSNumber)?.intValue ?? 0
        if let at = submaps.firstIndex(where: { $0.sid < 0 && $0.uid < 0 }) {
            submaps[at].sid = sid
            submaps[at].uid = uid
        } else if !submaps.contains(where: { $0.sid == sid && $0.uid == uid }) {
            submaps.append(Submap(index: submaps.count, sid: sid, uid: uid))
        }
        log("子图已建立：sid=\(sid) uid=\(uid)（现有 \(submaps.count) 张）")
    }

    // MARK: - 图片

    private func decodeImage(_ base64: String) -> UIImage? {
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
              let image = UIImage(data: data) else {
            log("图 base64 解不开（\(base64.count) 字符）")
            return nil
        }
        mapImageBase64Bytes += data.count
        return image
    }

    /// 兜底：某些版本可能真的直接推裸 base64（不是 `sync_data_from_zenbo:` 包着的）。
    private func decodeMap(_ base64: String) {
        guard let image = decodeImage(base64) else { return }
        mapImage = image
        log("收到裸 base64 地图 \(Int(image.size.width))x\(Int(image.size.height))")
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
