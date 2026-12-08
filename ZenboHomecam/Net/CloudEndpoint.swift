import Foundation

struct CloudError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

/// HTTPS base for the fake cloud. The phone always talks to Node on 443;
/// Node reverse-proxies REST to Python :8443 and serves Socket.IO itself.
struct CloudEndpoint {
    let host: String
    let port: Int

    var displayBase: String { "https://\(host):\(port)" }

    init(settings: AppSettings) throws {
        let override = settings.domainOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = override.isEmpty ? settings.host : override
        let host = Self.normalizeHost(raw)
        guard !host.isEmpty else {
            throw CloudError("请填写假云端主机，或域名覆盖。")
        }
        guard (1...65535).contains(settings.port) else {
            throw CloudError("端口无效。")
        }
        self.host = host
        self.port = settings.port
    }

    func url(path: String) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = port
        components.path = path.hasPrefix("/") ? path : "/" + path
        guard let url = components.url else {
            throw CloudError("无法拼出地址 \(displayBase)\(path)")
        }
        return url
    }

    /// Engine.IO 3 endpoint. Polling uses https; the upgrade uses wss.
    func socketURL(transport: String, sid: String?) throws -> URL {
        var components = URLComponents()
        components.scheme = transport == "websocket" ? "wss" : "https"
        components.host = host
        components.port = port
        components.path = "/socket.io/"
        var items = [
            URLQueryItem(name: "EIO", value: "3"),
            URLQueryItem(name: "transport", value: transport),
        ]
        if let sid {
            items.append(URLQueryItem(name: "sid", value: sid))
        }
        if transport == "polling" {
            let stamp = String(Int(Date().timeIntervalSince1970 * 1000), radix: 36)
            items.append(URLQueryItem(name: "t", value: stamp))
        }
        components.queryItems = items
        guard let url = components.url else {
            throw CloudError("无法拼出 Socket.IO 地址")
        }
        return url
    }

    /// Strip scheme, path, and an accidental `:port`. The port field is authoritative.
    static func normalizeHost(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("https://") {
            text.removeFirst("https://".count)
        } else if text.hasPrefix("http://") {
            text.removeFirst("http://".count)
        }
        if let slash = text.firstIndex(of: "/") {
            text = String(text[..<slash])
        }
        if let colon = text.firstIndex(of: ":") {
            text = String(text[..<colon])
        }
        return text
    }
}
