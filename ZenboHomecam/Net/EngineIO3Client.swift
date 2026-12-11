import Foundation

/// Engine.IO 3 payload codec (Socket.IO v2 / the protocol `allowEIO3` speaks).
///
/// Polling frames are `<utf16Length>:<packet>` concatenated. The length is the
/// JavaScript string length, which matches Swift `utf16.count` for BMP text.
/// WebSocket frames are a single raw packet with no length prefix.
/// A polling POST acknowledgement is the literal `ok`.
enum EngineIOCodec {
    static func encode(_ packets: [String]) -> String {
        packets.map { "\($0.utf16.count):\($0)" }.joined()
    }

    static func decode(_ text: String) -> [String] {
        if text.isEmpty || text == "ok" { return [] }
        let units = Array(text.utf16)
        var packets: [String] = []
        var index = 0
        while index < units.count {
            var length = 0
            var sawDigit = false
            while index < units.count, units[index] >= 48, units[index] <= 57 {
                sawDigit = true
                length = length * 10 + Int(units[index] - 48)
                index += 1
                if length > 2_000_000 { return packets }
            }
            guard sawDigit, index < units.count, units[index] == 58 else {
                return packets.isEmpty ? [text] : packets
            }
            index += 1
            let end = index + length
            guard end <= units.count else { return packets }
            let slice = Array(units[index..<end])
            let packet = slice.withUnsafeBufferPointer { buffer -> String in
                guard let base = buffer.baseAddress else { return "" }
                return String(utf16CodeUnits: base, count: buffer.count)
            }
            packets.append(packet)
            index = end
        }
        return packets
    }

    /// Fixtures captured against socket.io 4.8 with `allowEIO3: true`.
    static func selfCheck() -> Bool {
        let ready = "42[\"receive_call_ready\",\"room-1\"]"
        let signal = "42[\"answer_signal\"]"
        guard ready.utf16.count == 33, signal.utf16.count == 19 else { return false }
        let blob = "33:\(ready)19:\(signal)"
        let parts = decode(blob)
        guard parts == [ready, signal] else { return false }
        guard encode([ready, signal]) == blob else { return false }
        let hello = "42[\"send_msg\",\"你好\"]"
        guard hello.utf16.count == 19 else { return false }
        guard decode(encode([hello])) == [hello] else { return false }
        guard decode("ok").isEmpty, decode("").isEmpty else { return false }
        guard decode("2:40") == ["40"] else { return false }
        return true
    }
}

enum EngineIOError: LocalizedError {
    case badURL
    case handshake(String)
    case timeout(String)
    case closed(String)

    var errorDescription: String? {
        switch self {
        case .badURL: return "Socket.IO 地址无效"
        case .handshake(let message): return "Socket.IO 握手失败：\(message)"
        case .timeout(let message): return message
        case .closed(let message): return message
        }
    }
}

private enum TransportMode {
    case idle
    case negotiating
    case websocket
    case polling
    case dead
}

/// Minimal Engine.IO 3 / Socket.IO v2 client.
///
/// Sequence verified against socket.io 4 with `allowEIO3`:
/// 1. GET `/socket.io/?EIO=3&transport=polling` → length-prefixed open packet (`0{sid,...}`).
/// 2. Upgrade WebSocket, send `2probe`, wait `3probe`, send `5`, then read `40`.
/// 3. If the upgrade fails, long-poll instead. The next poll body is `2:40`.
/// 4. Events are engine message packets: `42["name", ...args]`.
/// 5. Server ping is `2`; client pong is `3`.
final class EngineIO3Client: NSObject {
    var onLog: ((String) -> Void)?
    var onEvent: ((String, [Any]) -> Void)?
    var onDisconnect: ((String) -> Void)?

    private let trust: ServerTrustDelegate
    private let endpoint: CloudEndpoint
    private let stateLock = NSLock()
    private var session: URLSession?
    private var sid: String?
    private var mode: TransportMode = .idle
    private var webSocket: URLSessionWebSocketTask?
    private var webSocketReady = false

    // 【2026-12-10】丢心跳判死。
    // 以前只做"收到 ping 就回 pong"，没有任何超时判断：链路半开（Wi-Fi 切换、
    // 假云端重启、机器人断线）时 socket 对象还活着，但一个包都发不出去，
    // 界面就一直停在"已连接"，点看家永远等不到回应。
    private var pingIntervalMs = 25_000
    private var lastServerPacketAt = Date()
    private var heartbeatTimer: Timer?
    private var polling = false
    private var pollTask: Task<Void, Never>?
    private var pendingPosts: [String] = []
    private var postInFlight = false
    private var socketReady = false
    private var loggedPing = false
    private var intentionalClose = false
    private var upgradeDecided = false
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var upgradeContinuation: CheckedContinuation<Void, Error>?

    init(endpoint: CloudEndpoint, trustSelfSigned: Bool) {
        self.endpoint = endpoint
        self.trust = ServerTrustDelegate(trustSelfSigned: trustSelfSigned)
        super.init()
        trust.onWebSocketOpen = { [weak self] in
            self?.webSocketDidOpen()
        }
        trust.onWebSocketClose = { [weak self] why in
            self?.webSocketDidClose(why)
        }
    }

    /// Resolves when the Socket.IO namespace connect packet (`40`) has arrived.
    func connect() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 70
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = false
        configuration.httpAdditionalHeaders = ["User-Agent": "ZenboHomecam/0.1 (iOS; phase1)"]
        let session = URLSession(configuration: configuration, delegate: trust, delegateQueue: nil)
        self.session = session

        let handshakeURL = try endpoint.socketURL(transport: "polling", sid: nil)
        onLog?("握手 \(handshakeURL.absoluteString)")
        let (data, response) = try await session.data(from: handshakeURL)
        let http = response as? HTTPURLResponse
        let text = String(decoding: data, as: UTF8.self)
        guard http?.statusCode == 200 else {
            throw EngineIOError.handshake("HTTP \(http?.statusCode ?? 0) \(text.prefix(160))")
        }
        let packets = EngineIOCodec.decode(text)
        guard let openPacket = packets.first(where: { $0.first == "0" }) else {
            throw EngineIOError.handshake("没有 open 包 \(text.prefix(160))")
        }
        let info = try parseOpen(String(openPacket.dropFirst()))
        stateLock.lock()
        sid = info.sid
        mode = .negotiating
        upgradeDecided = false
        stateLock.unlock()
        onLog?("sid=\(info.sid) ping=\(info.pingInterval)ms upgrades=\(info.upgrades.joined(separator: ","))")
        pingIntervalMs = max(5000, info.pingInterval)
        lastServerPacketAt = Date()
        startHeartbeatWatchdog()
        for packet in packets where packet.first != "0" {
            handleEnginePacket(packet)
        }

        if info.upgrades.contains("websocket") {
            do {
                try await upgradeWebSocket()
            } catch {
                onLog?("WebSocket 不可用（\(error.localizedDescription)），改走 polling")
                fallBackToPolling()
            }
        } else {
            fallBackToPolling()
        }
        try await waitUntilSocketReady()
    }

    func emit(event: String, args: [Any]) {
        var payload: [Any] = [event]
        payload.append(contentsOf: args)
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            onLog?("!无法编码事件 \(event)")
            return
        }
        onLog?("→ \(event) \(Self.describe(args))")
        sendEngine("42" + json)
    }

    func close() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        stateLock.lock()
        intentionalClose = true
        mode = .dead
        let socket = session
        let task = pollTask
        let ws = webSocket
        stateLock.unlock()
        task?.cancel()
        ws?.cancel(with: .normalClosure, reason: nil)
        socket?.invalidateAndCancel()
        failPending(EngineIOError.closed("已关闭"))
    }

    // MARK: - Upgrade

    private func upgradeWebSocket() async throws {
        let url = try endpoint.socketURL(transport: "websocket", sid: sid)
        onLog?("升级 WebSocket")
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stateLock.lock()
            upgradeContinuation = continuation
            stateLock.unlock()
            let task = session?.webSocketTask(with: url)
            stateLock.lock()
            webSocket = task
            stateLock.unlock()
            task?.resume()
            listen()
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                self?.failUpgradeIfPending(EngineIOError.timeout("WebSocket 升级超时"))
            }
        }
    }

    private func webSocketDidOpen() {
        onLog?("WebSocket 已打开，发送 2probe")
        webSocket?.send(.string("2probe")) { [weak self] error in
            if let error {
                self?.onLog?("!2probe 发送失败 \(error.localizedDescription)")
            }
        }
    }

    private func webSocketDidClose(_ why: String) {
        stateLock.lock()
        let current = mode
        let intentional = intentionalClose
        stateLock.unlock()
        if current == .websocket && !intentional {
            handleDead("WebSocket 关闭 \(why)")
        } else if current == .negotiating {
            failUpgradeIfPending(EngineIOError.closed("WebSocket 关闭 \(why)"))
        }
    }

    private func listen() {
        webSocket?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                let text: String
                switch message {
                case .string(let value):
                    text = value
                case .data(let data):
                    text = String(decoding: data, as: UTF8.self)
                @unknown default:
                    text = ""
                }
                if !text.isEmpty {
                    self.handleEnginePacket(text)
                }
                self.listen()
            case .failure(let error):
                self.stateLock.lock()
                let current = self.mode
                let intentional = self.intentionalClose
                self.stateLock.unlock()
                if current == .websocket && !intentional {
                    self.handleDead("WebSocket \(error.localizedDescription)")
                } else if current == .negotiating {
                    self.failUpgradeIfPending(error)
                }
            }
        }
    }

    private func fallBackToPolling() {
        stateLock.lock()
        mode = .polling
        webSocketReady = false
        let ws = webSocket
        webSocket = nil
        stateLock.unlock()
        ws?.cancel(with: .goingAway, reason: nil)
        startPolling()
    }

    // MARK: - Polling

    private func startPolling() {
        stateLock.lock()
        if polling {
            stateLock.unlock()
            return
        }
        polling = true
        stateLock.unlock()
        pollTask = Task { [weak self] in
            await self?.pollLoop()
        }
    }

    private func pollLoop() async {
        while !Task.isCancelled {
            stateLock.lock()
            let current = mode
            let activeSession = session
            stateLock.unlock()
            guard current == .polling, let activeSession else { return }
            do {
                let url = try endpoint.socketURL(transport: "polling", sid: sid)
                let (data, response) = try await activeSession.data(from: url)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let text = String(decoding: data, as: UTF8.self)
                if status == 400 {
                    handleDead("polling 400 \(text.prefix(120))")
                    return
                }
                if status != 200 {
                    onLog?("!poll HTTP \(status) \(text.prefix(120))")
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    continue
                }
                for packet in EngineIOCodec.decode(text) {
                    handleEnginePacket(packet)
                }
            } catch {
                if Task.isCancelled { return }
                stateLock.lock()
                let current = mode
                stateLock.unlock()
                if current != .polling { return }
                onLog?("!poll \(error.localizedDescription)")
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
        }
    }

    // MARK: - Packets

    private func handleEnginePacket(_ packet: String) {
        lastServerPacketAt = Date()
        stateLock.lock()
        let current = mode
        stateLock.unlock()
        if current == .dead || current == .idle { return }
        guard let kind = packet.first else { return }
        switch kind {
        case "0":
            onLog?("收到额外 open \(packet.prefix(80))")
        case "1":
            handleDead("服务器关闭连接")
        case "2":
            if packet == "2probe" {
                onLog?("收到 2probe")
            } else {
                if !loggedPing {
                    loggedPing = true
                    onLog?("心跳已开始（之后的 ping/pong 不再逐条写日志）")
                }
                sendEngine("3")
            }
        case "3":
            if packet == "3probe" {
                stateLock.lock()
                let continuation = claimUpgradeLocked(allowAnyMode: false)
                if continuation != nil {
                    webSocketReady = true
                    mode = .websocket
                }
                stateLock.unlock()
                guard let continuation else { return }
                onLog?("收到 3probe，发送 upgrade")
                sendEngine("5")
                continuation.resume()
            }
        case "4":
            handleSocketIO(String(packet.dropFirst()))
        case "5", "6":
            break
        default:
            onLog?("未知 engine 包 \(packet.prefix(80))")
        }
    }

    private func handleSocketIO(_ packet: String) {
        guard let type = packet.first else { return }
        var rest = String(packet.dropFirst())
        if rest.hasPrefix("/") {
            guard let comma = rest.firstIndex(of: ",") else { return }
            rest = String(rest[rest.index(after: comma)...])
        }
        switch type {
        case "0":
            onLog?("命名空间已连接")
            markSocketReady()
        case "1":
            handleDead("socket.io disconnect")
        case "2":
            deliverEvent(rest)
        case "4":
            onLog?("!socket.io error \(rest)")
            onEvent?("error", [rest])
        default:
            onLog?("未处理的 socket.io 包 \(packet.prefix(120))")
        }
    }

    private func deliverEvent(_ rest: String) {
        var body = rest
        let digits = body.prefix(while: { $0.isNumber })
        if !digits.isEmpty {
            body.removeFirst(digits.count)
        }
        guard let data = body.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let name = array.first as? String else {
            onLog?("!无法解析事件 \(rest.prefix(160))")
            return
        }
        onEvent?(name, Array(array.dropFirst()))
    }

    private func sendEngine(_ packet: String) {
        stateLock.lock()
        let socket = webSocket
        let useWebSocket = webSocketReady && mode == .websocket
        let alive = mode != .dead
        stateLock.unlock()
        guard alive else { return }
        if useWebSocket, let socket {
            socket.send(.string(packet)) { [weak self] error in
                if let error {
                    self?.onLog?("!WebSocket 发送失败 \(error.localizedDescription)")
                }
            }
            return
        }
        enqueuePost(packet)
    }

    private func enqueuePost(_ packet: String) {
        stateLock.lock()
        pendingPosts.append(packet)
        let busy = postInFlight
        if !busy { postInFlight = true }
        stateLock.unlock()
        if !busy {
            flushPost()
        }
    }

    private func flushPost() {
        stateLock.lock()
        let packets = pendingPosts
        pendingPosts.removeAll()
        let activeSession = session
        let currentSid = sid
        let currentMode = mode
        stateLock.unlock()
        guard currentMode != .dead, let activeSession, let currentSid, !packets.isEmpty else {
            stateLock.lock()
            postInFlight = false
            let more = !pendingPosts.isEmpty && mode != .dead
            if more { postInFlight = true }
            stateLock.unlock()
            if more { flushPost() }
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let url = try self.endpoint.socketURL(transport: "polling", sid: currentSid)
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("text/plain; charset=UTF-8", forHTTPHeaderField: "Content-Type")
                let body = EngineIOCodec.encode(packets)
                request.httpBody = Data(body.utf8)
                let (data, response) = try await activeSession.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let text = String(decoding: data, as: UTF8.self)
                if status != 200 {
                    self.onLog?("!POST HTTP \(status) \(text.prefix(160))")
                }
                for packet in EngineIOCodec.decode(text) {
                    self.handleEnginePacket(packet)
                }
            } catch {
                self.onLog?("!POST \(error.localizedDescription)")
            }
            self.stateLock.lock()
            self.postInFlight = false
            let more = !self.pendingPosts.isEmpty && self.mode != .dead
            if more { self.postInFlight = true }
            self.stateLock.unlock()
            if more { self.flushPost() }
        }
    }

    // MARK: - Ready gates

    private func waitUntilSocketReady() async throws {
        stateLock.lock()
        if socketReady {
            stateLock.unlock()
            return
        }
        stateLock.unlock()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stateLock.lock()
            if socketReady {
                stateLock.unlock()
                continuation.resume()
                return
            }
            readyContinuation = continuation
            stateLock.unlock()
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                self?.failReadyIfPending(EngineIOError.timeout("12 秒内没有收到 Socket.IO 连接包 40"))
            }
        }
    }

    private func markSocketReady() {
        stateLock.lock()
        socketReady = true
        let continuation = readyContinuation
        readyContinuation = nil
        stateLock.unlock()
        continuation?.resume()
    }

    /// Caller must hold `stateLock`. The first caller wins. A successful probe
    /// only wins while the transport is still negotiating; cancel/timeout can
    /// win from any mode so `connect()` does not stay suspended.
    private func claimUpgradeLocked(allowAnyMode: Bool) -> CheckedContinuation<Void, Error>? {
        guard !upgradeDecided else { return nil }
        if !allowAnyMode && mode != .negotiating { return nil }
        upgradeDecided = true
        let continuation = upgradeContinuation
        upgradeContinuation = nil
        return continuation
    }

    private func failUpgradeIfPending(_ error: Error) {
        stateLock.lock()
        let continuation = claimUpgradeLocked(allowAnyMode: true)
        stateLock.unlock()
        continuation?.resume(throwing: error)
    }

    private func failReadyIfPending(_ error: Error) {
        stateLock.lock()
        if socketReady {
            stateLock.unlock()
            return
        }
        let continuation = readyContinuation
        readyContinuation = nil
        stateLock.unlock()
        continuation?.resume(throwing: error)
    }

    private func failPending(_ error: Error) {
        failUpgradeIfPending(error)
        failReadyIfPending(error)
    }

    /// 每半个 ping 周期查一次"多久没收到服务器任何包"，超过 2.2 个周期判死。
    /// 半开链路不会触发 onDisconnect，只能靠这个把它揪出来。
    private func startHeartbeatWatchdog() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.heartbeatTimer?.invalidate()
            let tick = max(4.0, Double(self.pingIntervalMs) / 2000.0)
            self.heartbeatTimer = Timer.scheduledTimer(withTimeInterval: tick, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.stateLock.lock()
                let current = self.mode
                self.stateLock.unlock()
                if current == .dead || current == .idle { return }
                // 【2026-12-11 16:20】主动发 ping，治 62 秒周期性断线。
                // 服务器是 socket.io v4（engine.io v4：客户端发 ping、服务器回 pong），
                // 而本客户端按 EIO=3 语义只会等服务器发 ping ⇒ 双方都不发，
                // 25 秒 pingInterval × 2.45 tick ≈ 62 秒后连接被判死重连。
                // 这里每半个 pingInterval 主动发一次 "2"，服务器回 "3"，
                // 同时也会刷新 lastServerPacketAt，让下面的判死阈值可以放宽。
                self.sendEngine("2")
                let gap = Date().timeIntervalSince(self.lastServerPacketAt)
                let limit = Double(self.pingIntervalMs) * 3.0 / 1000.0
                if gap > limit {
                    self.onLog?("心跳超时：\(Int(gap)) 秒没收到服务器包，判定断开")
                    self.handleDead("心跳超时")
                }
            }
        }
    }

    private func handleDead(_ reason: String) {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        stateLock.lock()
        if mode == .dead {
            stateLock.unlock()
            return
        }
        mode = .dead
        let intentional = intentionalClose
        stateLock.unlock()
        if !intentional {
            onLog?("!断开 \(reason)")
            onDisconnect?(reason)
        }
        failPending(EngineIOError.closed(reason))
    }

    private func parseOpen(_ jsonText: String) throws -> (sid: String, upgrades: [String], pingInterval: Int) {
        guard let data = jsonText.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sid = object["sid"] as? String, !sid.isEmpty else {
            throw EngineIOError.handshake("open 包无法解析 \(jsonText.prefix(120))")
        }
        let upgrades = object["upgrades"] as? [String] ?? []
        let pingInterval = object["pingInterval"] as? Int ?? 25_000
        return (sid, upgrades, pingInterval)
    }

    private static func describe(_ args: [Any]) -> String {
        guard JSONSerialization.isValidJSONObject(args),
              let data = try? JSONSerialization.data(withJSONObject: args),
              let text = String(data: data, encoding: .utf8) else {
            return String(describing: args)
        }
        if text.count <= 500 { return text }
        return String(text.prefix(500)) + "…"
    }
}
