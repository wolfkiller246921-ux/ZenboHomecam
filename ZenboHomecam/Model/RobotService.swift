import AVFoundation
import Foundation

/// Shared state for the music, video and settings tabs.
///
/// All three talk to the robot's own 8765 service. The homecam tab keeps using
/// Socket.IO + WebRTC and never touches this service's camera endpoints.
@MainActor
final class RobotService: ObservableObject {
    @Published var host: String {
        didSet { UserDefaults.standard.set(host, forKey: "robotweb.host") }
    }
    @Published var port: Int {
        didSet { UserDefaults.standard.set(port, forKey: "robotweb.port") }
    }
    @Published var password: String {
        didSet { UserDefaults.standard.set(password, forKey: "robotweb.pw") }
    }

    @Published var connected = false
    @Published var message = "还没连上机器人网页服务"

    // Music
    @Published var query = "儿歌"
    @Published var songs: [Song] = []
    @Published var loadingSongs = false
    @Published var nowTitle = ""
    @Published var nowArtist = ""
    @Published var playing = false
    @Published var paused = false
    @Published var positionMs = 0
    @Published var durationMs = 0
    @Published var musicVolume = 0
    @Published var volumeMax = 15
    @Published var playOnRobot = true

    // Video
    @Published var videoLink = ""
    @Published var videoTitle = ""
    @Published var videoMessage = ""
    @Published var videoPlaying = false
    @Published var videoPos = 0.0
    @Published var videoDur = 0.0
    @Published var videoVolume = 100
    @Published var quality = 0
    @Published var qualityName = ""

    // Status and settings
    @Published var robotVersion = ""
    @Published var battery = 0
    @Published var charging = false
    @Published var diskFree = ""
    @Published var nasBase = ""
    @Published var newPassword = ""
    @Published var lastError = ""

    private var api: RobotWebAPI?
    private var pollTask: Task<Void, Never>?
    private let player = AVPlayer()

    init() {
        let defaults = UserDefaults.standard
        host = defaults.string(forKey: "robotweb.host") ?? "192.168.1.138"
        let savedPort = defaults.integer(forKey: "robotweb.port")
        port = savedPort == 0 ? 8765 : savedPort
        password = defaults.string(forKey: "robotweb.pw") ?? "1234"
    }

    // MARK: - Connection

    func connect() async {
        api = RobotWebAPI(host: host, port: port)
        do {
            let result = try await api!.login(password: password)
            guard (result["ok"] as? Bool) == true else {
                connected = false
                message = "登录被拒（密码不对？）"
                return
            }
            connected = true
            message = "已连上 \(host):\(port)"
            lastError = ""
            await refreshRobot()
            await refreshMusic()
            await refreshVideo()
            startPolling()
        } catch {
            connected = false
            message = "连不上 \(host):\(port)：\(error.localizedDescription)"
        }
    }

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self, self.connected else { return }
                await self.refreshMusic()
                await self.refreshVideo()
            }
        }
    }

    // MARK: - Robot status

    func refreshRobot() async {
        guard let api else { return }
        if let health = try? await api.get("/health") {
            robotVersion = health["version"] as? String ?? ""
            battery = health["batt"] as? Int ?? 0
            charging = health["charging"] as? Bool ?? false
            if let free = health["diskFree"] as? Int {
                diskFree = String(format: "%.1f GB", Double(free) / 1_073_741_824)
            }
        }
        if let cfg = try? await api.get("/cfg") {
            nasBase = cfg["nas"] as? String ?? nasBase
        }
        if let status = try? await api.get("/status") {
            videoVolume = (status["vol"] as? Int) ?? videoVolume
            qualityName = status["qnName"] as? String ?? qualityName
        }
    }

    // MARK: - Music

    func search() async {
        guard let api, connected else { return }
        loadingSongs = true
        defer { loadingSongs = false }
        do {
            let result = try await api.get("/mlist", query: ["q": query, "limit": "40"])
            let raw = result["items"] as? [[String: Any]] ?? []
            songs = raw.compactMap { Song.from($0) }
            if songs.isEmpty {
                lastError = (result["nasOk"] as? Bool == false)
                    ? "曲库没连上：电脑上的音乐中转没开（\(nasBase)）"
                    : "没找到歌"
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
        nowTitle = stat["title"] as? String ?? ""
        nowArtist = stat["artist"] as? String ?? ""
        playing = stat["playing"] as? Bool ?? false
        paused = stat["paused"] as? Bool ?? false
        positionMs = stat["pos"] as? Int ?? 0
        durationMs = stat["dur"] as? Int ?? 0
        musicVolume = stat["vol"] as? Int ?? musicVolume
        volumeMax = stat["volMax"] as? Int ?? volumeMax
    }

    func play(_ song: Song) async {
        if playOnRobot {
            guard let api else { return }
            _ = try? await api.post(
                "/mplay",
                query: ["url": song.url, "t": song.title],
                form: ["url": song.url, "t": song.title]
            )
            nowTitle = song.title
            nowArtist = song.artist
        } else {
            player.replaceCurrentItem(with: AVPlayerItem(url: URL(string: song.url) ?? URL(string: "about:blank")!))
            player.play()
            nowTitle = song.title
            nowArtist = song.artist
        }
        await refreshMusic()
    }

    func togglePause() async {
        if playOnRobot {
            guard let api else { return }
            _ = try? await api.get("/mpause")
            await refreshMusic()
        } else {
            if player.timeControlStatus == .playing {
                player.pause()
            } else {
                player.play()
            }
        }
    }

    func next() async {
        guard let api, playOnRobot else { return }
        _ = try? await api.get("/mnext")
        await refreshMusic()
    }

    func previous() async {
        guard let api, playOnRobot else { return }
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

    func setMusicVolume(_ value: Int) async {
        guard let api else { return }
        musicVolume = value
        _ = try? await api.post("/mvol", form: ["n": String(value)])
    }

    func stopMusic() async {
        guard let api else { return }
        _ = try? await api.post("/mstop")
        player.pause()
        await refreshMusic()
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

    func setVideoVolume(_ value: Int) async {
        guard let api else { return }
        videoVolume = value
        _ = try? await api.post("/vol", form: ["v": String(value)])
    }

    func refreshVideo() async {
        guard let api, connected else { return }
        guard let status = try? await api.get("/status") else { return }
        videoTitle = status["title"] as? String ?? ""
        videoMessage = status["msg"] as? String ?? videoMessage
        videoPlaying = status["playing"] as? Bool ?? false
        videoPlaying = videoPlaying && !((status["paused"] as? Bool) ?? false)
        let pos = status["pos"] as? Int ?? 0
        let dur = status["dur"] as? Int ?? 0
        videoPos = Double(pos)
        videoDur = Double(dur)
        videoVolume = status["vol"] as? Int ?? videoVolume
        qualityName = status["qnName"] as? String ?? qualityName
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
