import AVFoundation
import CoreImage
import Foundation
import UIKit

/// Shared state for the music, video and settings tabs.
///
/// All three talk to the robot's own 8765 service. The homecam tab keeps using
/// Socket.IO + WebRTC and never touches this service's camera endpoints.
@MainActor
final class RobotService: ObservableObject {
    @Published var host: String {
        didSet { UserDefaults.standard.set(host, forKey: "robotweb.host2") }
    }
    @Published var port: Int {
        didSet { UserDefaults.standard.set(port, forKey: "robotweb.port") }
    }
    @Published var password: String {
        didSet { UserDefaults.standard.set(password, forKey: "robotweb.pw") }
    }

    @Published var connected = false
    @Published var message = "还没连上机器人网页服务"
    /// 机器人自己的时钟（毫秒）。用来和家长监护账本里的 mode_start_time 对齐。
    @Published var robotNowMs: Double = 0

    // Music
    // 【2026-12-11 17:20】默认留空：空关键词搜 local 会返回本机全部曲目，
    // 进页面直接能看到列表；填 "儿歌" 会把本地 11 首过滤成 0 条。
    @Published var query = ""
    @Published var songs: [Song] = []
    @Published var loadingSongs = false
    @Published var nowTitle = ""
    @Published var nowArtist = ""
    @Published var playing = false
    @Published var paused = false
    @Published var preparing = false
    @Published var positionMs = 0
    @Published var durationMs = 0
    // 【4.9.315】下载进度 + 准备中的歌名（机器人 /mstat 的 pending/dlDone/dlTotal）
    @Published var musicPending = ""
    @Published var dlDone = 0
    @Published var dlTotal = 0
    /// 【4.9.315】在机器人上播放（true）还是手机本机听（false）；持久化，默认 true 保持原行为。
    @Published var playOnRobot = true {
        didSet { UserDefaults.standard.set(playOnRobot, forKey: "robotweb.playOnRobot") }
    }
    /// 【4.9.315】提醒铃声：builtin / notify / alarm / ring（机器人 /cfg 的 ring 字段）
    @Published var ringtone = "builtin"
    @Published var searched = false
    /// auto = 本机 → 曲库 → 网易；也可以强制 local / nas / netease。
    /// 【2026-12-11】默认「本机」：NAS 曲库和网易云都要经电脑中转跨网，
    /// 一次 3~20 秒，开机即搜会把首屏拖住。默认列本机（秒回），
    /// 搜索或切音源时再去问 NAS / 网易云。
    @Published var musicSource = "local"

    /// Robot media volume, 0...volumeMax. One slider drives the robot's own
    /// STREAM_MUSIC level, and the video player is kept at the same percentage.
    @Published var robotVolume = 0
    @Published var volumeMax = 15

    // Video
    @Published var videoLink = ""
    @Published var videoTitle = ""
    @Published var videoMessage = ""
    @Published var videoPlaying = false
    @Published var videoPaused = false
    @Published var videoPos = 0.0
    @Published var videoDur = 0.0
    @Published var quality = 0
    @Published var qualityName = ""
    @Published var history: [VideoHistoryItem] = []

    // Bilibili login
    @Published var qrImage: UIImage?
    @Published var qrMessage = ""
    @Published var biliLoggedIn = false

    // Status and settings
    @Published var robotVersion = ""
    @Published var battery = 0
    @Published var charging = false
    @Published var diskFree = ""
    @Published var nasBase = ""
    @Published var robotLoad = ""
    /// 真实 CPU 使用率（0~100），-1 表示老版 APK 拿不到。
    @Published var robotCpuPercent = -1
    /// 负载卡的副行：核数 / 内存（短格式，放得进 1/3 屏宽的格子）。
    @Published var robotLoadDetail = ""
    @Published var newPassword = ""
    @Published var lastError = ""
    /// True while the call screen is up: the robot suppresses its wake word and
    /// runs the DDR at full speed, and we keep sending heartbeats.
    @Published var callBoost = false

    // Map, read-only. Never call /mapstart / /mapstop / /maprescan from here.
    @Published var mapImage: UIImage?
    @Published var mapMessage = ""
    @Published var mapRaw = ""

    private var api: RobotWebAPI?
    private var pollTask: Task<Void, Never>?
    private var connecting = false
    private var phoneTimeObserver: Any?
    private var qrTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private let player = AVPlayer()

    /// 【0.6.38】内置机器人 8765 默认网页密码：新装的 IPA 不用手填密码。
    /// 只在「没存过 / 还是老默认 1234」时使用；用户自己改过密码仍以保存的为准。
    static let defaultPassword = "tianlichao1218"

    init() {
        let defaults = UserDefaults.standard
        host = defaults.string(forKey: "robotweb.host2") ?? "192.168.1.137"
        let savedPort = defaults.integer(forKey: "robotweb.port")
        port = savedPort == 0 ? 8765 : savedPort
        let savedPw = defaults.string(forKey: "robotweb.pw") ?? ""
        if savedPw.isEmpty || savedPw == "1234" {
            password = Self.defaultPassword
            defaults.set(Self.defaultPassword, forKey: "robotweb.pw")
        } else {
            password = savedPw
        }
        if defaults.object(forKey: "robotweb.playOnRobot") != nil {
            playOnRobot = defaults.bool(forKey: "robotweb.playOnRobot")
        }
        // 【4.9.315】手机本机听（AVPlayer）时推进进度条
        phoneTimeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, !self.playOnRobot else { return }
                let sec = CMTimeGetSeconds(time)
                if sec.isFinite { self.positionMs = Int(sec * 1000) }
                if let item = self.player.currentItem {
                    let ds = CMTimeGetSeconds(item.duration)
                    if ds.isFinite && ds > 0 { self.durationMs = Int(ds * 1000) }
                }
            }
        }
    }

    // MARK: - Connection

    /// 【2026-12-10】回到前台时探一次活，坏了就地修好。
    /// 第一次失败可能已经被 401 自动重登救回来了，所以再试一次；两次都不行才整条重建。
    func probeAndRepair() async {
        guard let api else {
            await connect()
            return
        }
        if (try? await api.get("/health")) != nil { return }
        if (try? await api.get("/health")) != nil {
            message = "会话已自动恢复"
            connected = true
            return
        }
        connected = false
        message = "机器人服务已断开，正在重连…"
        await connect()
    }

    func connect() async {
        // 【4.9.315】启动时 scenePhase 和 RootTabs.task 会各调一次 connect → 两次 /login 并发。
        // 加个 in-flight 闸门，第二次直接返回，等第一次连完即可。
        if connecting { return }
        connecting = true
        defer { connecting = false }
        api = RobotWebAPI(host: host, port: port)
        do {
            let result = try await api!.login(password: password)
            guard (result["ok"] as? Bool) == true else {
                connected = false
                let serverMsg = result["msg"] as? String ?? "密码不对"
                message = "密码错误：机器人拒绝了当前「网页密码」（\(serverMsg)）。去 设置 → 机器人服务 核对；连续错 6 次会被锁 5 分钟"
                return
            }
            connected = true
            message = "已连上 \(host):\(port)"
            lastError = ""
            await refreshRobot()
            await refreshMusic()
            await refreshVideo()
            startPolling()
        } catch let e as WebError where e.httpStatus == 429 {
            connected = false
            message = "登录被临时锁定（不是网络问题）：\(e.message)。密码连续输错太多次，等 5 分钟后再点「连接」"
        } catch let e as WebError {
            connected = false
            message = "机器人返回异常：\(e.message)"
        } catch let e as URLError {
            connected = false
            switch e.code {
            case .timedOut:
                message = "机器人没有响应（连接超时）：确认手机和机器人在同一 Wi-Fi、机器人已开机"
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet:
                message = "连不上机器人服务器：网络不通，或机器人 8765 服务没开"
            default:
                message = "连不上机器人服务器（网络问题）：\(e.localizedDescription)"
            }
        } catch {
            connected = false
            message = "连不上机器人：\(error.localizedDescription)"
        }
    }

    /// 【2026-12-10】轮询失败计数：连续 3 次拿不到 /health 就把连接标记成断开。
    /// 以前这里是 `guard self.connected else { return }` + 一堆 `try?`，
    /// 会话失效或断网时界面永远显示"已连接"，实际操作全静默失败。
    private var pollFailures = 0

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self else { return }
                // 【4.9.315】以前 connected==false 直接 return，轮询任务永久死掉、重连后也不恢复，
                // 表现为「机器人已经在放，IPA 播放条一直不动」。现在只是跳过这一拍，连回来继续刷。
                if !self.connected { continue }
                let probe = try? await self.api?.get("/health")
                if probe == nil {
                    self.pollFailures += 1
                    if self.pollFailures >= 3 {
                        self.pollFailures = 0
                        self.connected = false
                        self.message = "机器人服务已断开，点「连接」重连"
                        self.lastError = "连续 3 次探活失败"
                    }
                } else {
                    self.pollFailures = 0
                }
                await self.refreshMusic()
                await self.refreshVideo()
            }
        }
    }

    // MARK: - Robot status

    /// 让机器人回充电座（8765 `/charge`）。之前只有通话页的数据通道能做，设置页没有入口。
    func goCharge() async {
        guard let api else {
            message = "还没连上机器人网页服务"
            return
        }
        do {
            _ = try await api.post("/charge")
            message = "已让机器人回充电座"
        } catch {
            message = "回充失败：\(error.localizedDescription)"
        }
    }

    func refreshRobot() async {
        guard let api else { return }
        if let health = try? await api.get("/health") {
            robotVersion = health["version"] as? String ?? ""
            battery = health["batt"] as? Int ?? 0
            charging = health["charging"] as? Bool ?? false
            // 【2026-12-10】机器人自己的时钟。家长监护的 mode_start_time 是它写的，
            // 用手机时钟去减会偏；两边都用这个钟，剩余时间才准。
            if let n = health["now"] as? NSNumber {
                robotNowMs = n.doubleValue
            } else if let n = health["now"] as? Double {
                robotNowMs = n
            }
            if let free = health["diskFree"] as? Int {
                diskFree = String(format: "%.1f GB", Double(free) / 1_073_741_824)
            }
        }
        if let cfg = try? await api.get("/cfg") {
            nasBase = cfg["nas"] as? String ?? nasBase
            ringtone = cfg["ring"] as? String ?? ringtone
        }
        await refreshSysInfo()
    }

    /// Battery and charging only, cheap enough to poll from the call screen.
    func refreshHealth() async {
        guard let api else { return }
        guard let health = try? await api.get("/health") else { return }
        battery = health["batt"] as? Int ?? battery
        charging = health["charging"] as? Bool ?? charging
        robotVersion = health["version"] as? String ?? robotVersion
    }

    /// Read-only map view. `mapimg` returns 404 until the robot has a snapshot.
    func loadMap() async {
        guard let api else {
            mapMessage = "还没连上 8765，去设置里改机器人 IP"
            return
        }
        if let body = try? await api.data("/mapimg"), let image = UIImage(data: body) {
            mapImage = image
            mapMessage = ""
        } else {
            mapImage = nil
            mapMessage = "机器人还没有地图快照（/mapimg 返回 404）"
        }
        if let state = try? await api.get("/map") {
            mapRaw = Self.pretty(state)
        } else {
            mapRaw = ""
        }
    }

    // MARK: 建图（2026-12-10 扩展）

    /// `/mapstat` 的结构化结果：状态、进度、位姿、与上一点的距离、错误码中文。
    @Published var mapStatInfo = MapStatInfo()
    @Published var mapBusy = false

    func loadMapStat() async {
        guard let api else { return }
        if let d = try? await api.get("/mapstat") {
            mapStatInfo = MapStatInfo(d)
        }
    }

    /// 拉地图并**按官方配色**转一次（白→灰、黑→白、其他→黑）。
    /// 不转的话 PGM 原始灰度图是反的，看起来又糊又白。
    func loadColoredMap() async {
        guard let api else {
            mapMessage = "还没连上 8765，去设置里改机器人 IP"
            return
        }
        if let body = try? await api.data("/mapimg"), let raw = UIImage(data: body) {
            mapImage = officialMapColors(raw)
            mapMessage = ""
        } else {
            mapImage = nil
            mapMessage = "机器人还没有地图快照（/mapimg 返回 404，先建一次图）"
        }
    }

    /// 建图控制：/mapstart /mapstop /mapmark /mapsub /mapmove /maprefresh。
    /// 每次都顺手刷新状态，免得界面停在旧读数上。
    @discardableResult
    func mapAction(_ path: String, form: [String: String] = [:]) async -> String {
        guard let api else { return "还没连上 8765" }
        mapBusy = true
        defer { mapBusy = false }
        do {
            let r = try await api.post(path, form: form)
            let msg = r["msg"] as? String ?? ""
            await loadMapStat()
            if path == "/mapstop" || path == "/maprefresh" || path == "/rescan" {
                await loadColoredMap()
            }
            return msg.isEmpty ? "好了" : msg
        } catch {
            return "没成功：\(error.localizedDescription)"
        }
    }

    private static func pretty(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys]
        ), let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    /// Robot load, so a laggy call can be blamed on the robot instead of guessed.
    func refreshSysInfo() async {
        guard let api, connected else { return }
        guard let info = try? await api.get("/sysinfo") else {
            robotLoad = "机器人版本太旧，没有 /sysinfo"
            return
        }
        let load1 = (info["load1"] as? NSNumber)?.doubleValue ?? 0
        let load5 = (info["load5"] as? NSNumber)?.doubleValue ?? 0
        let cores = (info["cores"] as? NSNumber)?.intValue ?? 4
        let availKb = (info["memAvailKb"] as? NSNumber)?.intValue ?? 0
        // 【2026-12-11】真实 CPU 使用率。load/cores 只是近似（还混了 IO 等待），
        // 用户要的是百分比，所以机器人侧改成读 /proc/stat 求差。旧版没有这个字段，返回 -1。
        robotCpuPercent = (info["cpuPercent"] as? NSNumber)?.intValue ?? -1
        if robotCpuPercent >= 0 {
            robotLoad = "\(robotCpuPercent)%"
            robotLoadDetail = "\(cores) 核 · 可用内存 \(availKb / 1024) MB"
        } else {
            // 老版 APK 没有 cpuPercent，退回 load 近似值
            let approx = cores > 0 ? Int((load1 / Double(cores) * 100).rounded()) : 0
            robotLoad = "\(min(approx, 100))%"
            robotLoadDetail = String(
                format: "%.2f / %.2f · %d 核 · 可用内存 %d MB",
                load1, load5, cores, availKb / 1024
            )
        }
    }

    // MARK: - Music

    func search() async {
        guard let api, connected else { return }
        loadingSongs = true
        searched = true
        defer { loadingSongs = false }
        do {
            let result = try await api.get(
                "/mlist",
                query: ["q": query, "src": musicSource, "n": "40"]
            )
            let raw = result["items"] as? [[String: Any]] ?? []
            songs = raw.compactMap { Song.from($0) }
            if songs.isEmpty {
                lastError = (result["nasOk"] as? Bool == false)
                    ? "曲库没连上：电脑上的音乐中转没开（\(nasBase)）"
                    : "没找到歌，换个词试试"
            } else {
                lastError = ""
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func refreshMusic() async {
        guard let api, connected else { return }
        guard let stat = try? await api.get("/mstat") else { return }
        // 【4.9.315】手机本机听模式：进度/歌名由 AVPlayer 维护，别被机器人的空状态盖掉
        if !playOnRobot {
            robotVolume = stat["vol"] as? Int ?? robotVolume
            volumeMax = stat["volMax"] as? Int ?? volumeMax
            return
        }
        nowTitle = stat["title"] as? String ?? ""
        nowArtist = stat["artist"] as? String ?? ""
        playing = stat["playing"] as? Bool ?? false
        paused = stat["paused"] as? Bool ?? false
        preparing = stat["preparing"] as? Bool ?? false
        positionMs = stat["pos"] as? Int ?? 0
        durationMs = stat["dur"] as? Int ?? 0
        musicPending = stat["pending"] as? String ?? ""
        dlDone = (stat["dlDone"] as? NSNumber)?.intValue ?? 0
        dlTotal = (stat["dlTotal"] as? NSNumber)?.intValue ?? 0
        robotVolume = stat["vol"] as? Int ?? robotVolume
        volumeMax = stat["volMax"] as? Int ?? volumeMax
        let error = stat["err"] as? String ?? ""
        if !error.isEmpty {
            lastError = error
        }
    }

    /// 【4.9.315】切换「机器人放 / 手机本机听」，两种模式互斥，切换时先把两边都停了。
    func setPlayOnRobot(_ value: Bool) async {
        if playOnRobot == value { return }
        if let api { _ = try? await api.post("/mstop") }
        player.pause()
        playing = false
        paused = false
        preparing = false
        positionMs = 0
        durationMs = 0
        musicPending = ""
        dlDone = 0
        dlTotal = 0
        playOnRobot = value
        await refreshMusic()
    }

    /// 【4.9.315】提醒铃声保存（机器人 /cfg ring=builtin|notify|alarm|ring）
    func saveRingtone(_ value: String) async {
        ringtone = value
        guard let api else { return }
        _ = try? await api.post("/cfg", form: ["ring": value])
    }

    func play(_ song: Song) async {
        guard let api else { return }
        if song.local {
            // 【4.9.315】「本机」曲目（机器人 MediaStore 里的）没法在手机放，自动切回机器人播放
            if !playOnRobot {
                playOnRobot = true
                lastError = "「本机」里的歌只能在机器人上播，已切回机器人播放"
            }
            // Local files sit in the robot's MediaStore; only the robot opens them.
            _ = try? await api.post(
                "/mplaylocal",
                query: ["id": song.id, "t": song.title],
                form: ["id": song.id, "t": song.title]
            )
        } else if playOnRobot {
            // 【4.9.315】点下去马上进「准备中」，别等 1 秒轮询；歌名先显示 pending 这首
            _ = try? await api.post(
                "/mplay",
                query: ["url": song.url, "t": song.title],
                form: ["url": song.url, "t": song.title]
            )
            preparing = true
            musicPending = song.title
            dlDone = 0
            dlTotal = 0
            nowTitle = ""
            nowArtist = song.artist
            playing = false
            paused = false
        } else if let url = URL(string: song.url) {
            // 【4.9.315】手机本机听：AVPlayer 放 NAS 流，机器人不出声
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
            player.play()
            nowTitle = song.title
            nowArtist = song.artist
            playing = true
            paused = false
            preparing = false
            positionMs = 0
            durationMs = 0
            return
        }
        nowTitle = song.title
        nowArtist = song.artist
        await refreshMusic()
    }

    func togglePause() async {
        // 【4.9.315】手机本机听模式：暂停/继续的是 AVPlayer 自己
        if !playOnRobot {
            guard playing || player.currentItem != nil else { return }
            if player.timeControlStatus == .playing {
                player.pause()
                paused = true
            } else {
                player.play()
                paused = false
            }
            playing = true
            return
        }
        guard let api else { return }
        _ = try? await api.get("/mpause")
        await refreshMusic()
    }

    func next() async {
        guard playOnRobot, let api else { return }
        _ = try? await api.get("/mnext")
        await refreshMusic()
    }

    func previous() async {
        guard playOnRobot, let api else { return }
        _ = try? await api.get("/mprev")
        await refreshMusic()
    }

    func seek(toMilliseconds ms: Int) async {
        if playOnRobot {
            guard let api else { return }
            _ = try? await api.post("/mseek", form: ["ms": String(ms)])
            await refreshMusic()
        } else {
            _ = await player.seek(to: CMTime(value: CMTimeValue(ms), timescale: 1000))
        }
    }

    func stopMusic() async {
        player.pause()
        if playOnRobot {
            guard let api else { return }
            _ = try? await api.post("/mstop")
        } else {
            playing = false
            paused = false
            preparing = false
            positionMs = 0
            durationMs = 0
        }
        await refreshMusic()
    }

    /// One control for the robot's own media volume. The video player has a
    /// 0...100 scale of its own, so it follows the same percentage.
    func setRobotVolume(_ value: Int) async {
        guard let api else { return }
        robotVolume = value
        _ = try? await api.post("/mvol", form: ["n": String(value)])
        let percent = Int(Double(value) / Double(max(volumeMax, 1)) * 100)
        _ = try? await api.post("/vol", form: ["v": String(percent)])
    }

    // MARK: - Video

    func playVideo() async {
        guard let api, !videoLink.isEmpty else { return }
        do {
            let result = try await api.post("/play", form: ["url": videoLink])
            videoMessage = result["msg"] as? String ?? ""
        } catch {
            videoMessage = error.localizedDescription
        }
    }

    func toggleVideoPause(_ pause: Bool) async {
        guard let api else { return }
        _ = try? await api.post("/pause", query: ["on": pause ? "1" : "0"], form: ["on": pause ? "1" : "0"])
        await refreshVideo()
    }

    func seekVideo(milliseconds: Int) async {
        guard let api else { return }
        _ = try? await api.post("/seek", form: ["ms": String(milliseconds)])
        await refreshVideo()
    }

    func setQuality(_ qn: Int) async {
        guard let api else { return }
        _ = try? await api.post("/quality", form: ["qn": String(qn)])
        quality = qn
        await refreshVideo()
    }

    func refreshVideo() async {
        guard let api, connected else { return }
        guard let status = try? await api.get("/status") else { return }
        videoTitle = status["title"] as? String ?? ""
        let msg = status["msg"] as? String ?? ""
        if !msg.isEmpty { videoMessage = msg }
        let isPaused = status["paused"] as? Bool ?? false
        videoPaused = isPaused
        videoPlaying = (status["playing"] as? Bool ?? false) && !isPaused
        videoPos = Double(status["pos"] as? Int ?? 0)
        videoDur = Double(status["dur"] as? Int ?? 0)
        qualityName = status["qnName"] as? String ?? qualityName
    }

    /// Stops the video and lets the robot fall back to its face screen.
    func stopVideo() async {
        guard let api else { return }
        _ = try? await api.post("/stop")
        videoTitle = ""
        videoMessage = "已停止"
        videoPlaying = false
        videoPaused = false
        videoPos = 0
        videoDur = 0
    }

    func loadHistory() async {
        guard let api, connected else { return }
        guard let result = try? await api.get("/history") else { return }
        let raw = result["items"] as? [[String: Any]] ?? (result["data"] as? [[String: Any]] ?? [])
        history = raw.compactMap { item in
            let url = item["u"] as? String ?? ""
            let title = item["t"] as? String ?? ""
            guard !url.isEmpty || !title.isEmpty else { return nil }
            return VideoHistoryItem(title: title.isEmpty ? url : title, url: url)
        }
    }

    func clearHistory() async {
        guard let api else { return }
        _ = try? await api.get("/histclear")
        history = []
    }

    // MARK: - Bilibili login by QR

    func startQrLogin() async {
        guard let api else { return }
        qrMessage = "正在取二维码…"
        guard let result = try? await api.get("/bqr"),
              (result["ok"] as? Bool) == true,
              let text = result["url"] as? String else {
            qrMessage = "取二维码失败"
            return
        }
        qrImage = Self.makeQRCode(text)
        qrMessage = "用 B 站 App 扫这个码"
        pollQr()
    }

    private func pollQr() {
        qrTask?.cancel()
        qrTask = Task { [weak self] in
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, let api = self.api else { return }
                guard let result = try? await api.get("/bpoll") else { continue }
                let state = result["state"] as? Int ?? -1
                let msg = result["msg"] as? String ?? ""
                if !msg.isEmpty { self.qrMessage = msg }
                if state == 0 {
                    self.biliLoggedIn = true
                    self.qrImage = nil
                    self.qrMessage = "登录成功"
                    return
                }
                if state == 86038 {
                    self.qrMessage = "二维码过期，重新点一次"
                    return
                }
            }
        }
    }

    private static func makeQRCode(_ text: String) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    // MARK: - Call boost (voice off + DDR high, with heartbeats)

    func beginCallBoost() async {
        guard !callBoost else { return }
        guard let api, connected else {
            // No 8765 means no wake-word suppression, which costs the robot a
            // whole core during a call. Say it plainly instead of failing mute.
            message = "未连上 8765，通话提速没有生效（去设置改机器人 IP）"
            return
        }
        callBoost = true
        let result = try? await api.get("/voicegate", query: ["on": "0", "ddr": "1"])
        if let ok = result?["ok"] as? Bool, ok {
            message = "通话中：已让机器人语音让路、DDR 提速"
        } else {
            message = "机器人不支持 voicegate（APK 未更新？）"
        }
        startHeartbeat()
    }

    func endCallBoost() async {
        guard callBoost else { return }
        callBoost = false
        heartbeatTask?.cancel()
        heartbeatTask = nil
        guard let api else { return }
        // Wait out the tail of the call audio before handing the microphone back
        // to the wake word, otherwise the robot wakes itself and sits listening.
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        _ = try? await api.get("/voicegate", query: ["on": "1"])
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                guard let self, self.callBoost, let api = self.api else { return }
                _ = try? await api.get("/voicegate", query: ["hb": "1"])
            }
        }
    }

    // MARK: - Settings

    func saveNas(_ value: String) async {
        guard let api else { return }
        _ = try? await api.post("/cfg", form: ["nas": value])
        nasBase = value
        message = "曲库地址已保存"
    }

    func changePassword() async {
        guard let api, newPassword.count >= 4 else {
            message = "密码至少 4 位"
            return
        }
        let result = try? await api.post("/setpw", form: ["pw": newPassword])
        if (result?["ok"] as? Bool) == true {
            password = newPassword
            newPassword = ""
            message = "密码已修改，下次连接用新密码"
        } else {
            message = "改密码失败"
        }
    }
}
