import Foundation
import Network

/// 官方建图的 TCP 信令通道（机器人 `9256`）。
///
/// 为什么要它：建图不走假云端，也不走 socket.io。手机直接 TCP 连机器人，
/// 机器人是服务端、主动发 WebRTC offer，客户端 answer。
/// 协议是**一行一条 JSON**（实测 `TCPChannelClient: Send: {...}` / `Got msg: ...`）。
///
/// 注意：SDP 里的换行是 JSON 字符串里的 `\r\n` 转义，真实字节流里没有裸换行，
/// 所以按 `\n` 切行是安全的。
final class SlamLink {

    enum State: Equatable {
        case idle
        case connecting
        case ready
        case failed(String)

        var text: String {
            switch self {
            case .idle: return "未连接"
            case .connecting: return "连接中…"
            case .ready: return "已连机器人"
            case .failed(let why): return "连不上：\(why)"
            }
        }
    }

    var onState: ((State) -> Void)?
    /// 收到一整行 JSON。
    var onLine: ((String) -> Void)?
    var onLog: ((String) -> Void)?

    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "zenbo.slam.link")
    private var buffer = Data()
    private(set) var state: State = .idle {
        didSet { if state != oldValue { onState?(state) } }
    }

    // MARK: - 连接

    /// 重试参数：机器人侧的 9256 是 `CalleeActivity` 起来之后才 `bind()` 的，
    /// 「点了开始就立刻连」会撞上 `Connection refused`（实测 11:33:08：我们 08 秒连，它 09.4 秒才 bind）。
    /// 所以这里允许补试几次，默认 12 次 × 0.5 秒 = 最多等 6 秒。
    private var retryRemaining = 0
    private var retryHost = ""
    private var retryPort: UInt16 = 9256
    private var retryScheduled = false
    private var closedByUser = false

    func connect(host: String, port: UInt16 = 9256, retries: Int = 12) {
        close()
        closedByUser = false
        retryHost = host
        retryPort = port
        retryRemaining = max(0, retries)
        dial(host: host, port: port)
    }

    private func dial(host: String, port: UInt16) {
        // 【2026-12-11 修正】`NWEndpoint.Port(rawValue:)` **是**可失败的（CI 报错原文：
        // "value of optional type 'NWEndpoint.Port?' must be unwrapped"）。
        // 上一版我误判成非可选、把 guard 去掉，结果编译挂在同一条上。
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            state = .failed("端口 \(port) 不合法")
            return
        }
        retryScheduled = false
        state = .connecting
        onLog?("连 \(host):\(port)" + (retryRemaining > 0 ? "（可重试 \(retryRemaining) 次）" : ""))
        let conn = NWConnection(
            to: .hostPort(host: NWEndpoint.Host(host), port: nwPort),
            using: .tcp
        )
        connection = conn

        // 显式标注类型：上面的 Port 错误会让推断链断掉，这里不标就会一起报
        // "cannot infer type of closure parameter"。
        conn.stateUpdateHandler = { [weak self] (newState: NWConnection.State) in
            guard let self else { return }
            switch newState {
            case .ready:
                self.onLog?("TCP 已连上")
                self.retryRemaining = 0
                self.state = .ready
                self.receiveLoop()
            case .failed(let error):
                self.onLog?("TCP 失败：\(error.localizedDescription)")
                self.scheduleRetry(finalState: .failed(error.localizedDescription))
            case .cancelled:
                if self.state == .ready { self.state = .idle }
            case .waiting(let error):
                // 端口没开时 iOS 报的是 `.waiting`（POSIX 61 Connection refused），不是 `.failed`，
                // 所以两个分支都要接。
                self.onLog?("TCP 等待：\(error.localizedDescription)")
                self.scheduleRetry(finalState: nil)
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    /// 还有次数就 0.5 秒后重拨；没次数了才落最终状态（这样上层不会在重试期间误判失败）。
    private func scheduleRetry(finalState: State?) {
        guard !closedByUser else { return }
        guard !retryScheduled else {
            if let finalState { state = finalState }
            return
        }
        guard retryRemaining > 0 else {
            if let finalState { state = finalState }
            return
        }
        retryScheduled = true
        retryRemaining -= 1
        onLog?("端口还没开，0.5 秒后重试（剩 \(retryRemaining) 次）")
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, !self.closedByUser else { return }
            self.dial(host: self.retryHost, port: self.retryPort)
        }
    }

    func close() {
        closedByUser = true
        retryScheduled = false
        retryRemaining = 0
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        buffer.removeAll()
        state = .idle
    }

    // MARK: - 发送

    /// 发一行（自动补 `\n`）。robot 侧按行读。
    func send(_ line: String) {
        guard let conn = connection else {
            onLog?("没连接，发不出去")
            return
        }
        guard let data = (line + "\n").data(using: .utf8) else { return }
        conn.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error {
                self?.onLog?("发送失败：\(error.localizedDescription)")
            }
        })
    }

    // MARK: - 接收

    private func receiveLoop() {
        guard let conn = connection else { return }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.drainBuffer()
            }
            if let error {
                self.onLog?("接收出错：\(error.localizedDescription)")
                self.state = .failed(error.localizedDescription)
                return
            }
            if isComplete {
                self.onLog?("机器人关闭了连接")
                self.state = .idle
                return
            }
            self.receiveLoop()
        }
    }

    private func drainBuffer() {
        while let nl = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let line = String(data: lineData, encoding: .utf8) else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            onLine?(trimmed)
        }
    }
}
