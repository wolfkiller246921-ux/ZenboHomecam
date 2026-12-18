import Foundation

struct WebError: LocalizedError {
    let message: String
    /// 非 nil 表示服务端返回了非 200 状态码（401 会话失效 / 429 密码输错被锁 / 其它 HTTP）
    let httpStatus: Int?
    var errorDescription: String? { message }
    init(_ message: String, status: Int? = nil) {
        self.message = message
        self.httpStatus = status
    }
}

struct Song: Identifiable, Equatable {
    let id: String
    let title: String
    let artist: String
    let url: String
    /// Robot-local files have no URL: they are opened by MediaStore id through
    /// `/mplaylocal`, not through `/mplay`.
    let local: Bool
    let source: String

    static func from(_ object: [String: Any]) -> Song? {
        let url = object["url"] as? String ?? ""
        let local = object["local"] as? Bool ?? false
        guard !url.isEmpty || local else { return nil }
        let rawId = object["id"].map { String(describing: $0) } ?? url
        return Song(
            id: rawId,
            title: object["title"] as? String ?? "未知曲目",
            artist: object["artist"] as? String ?? "",
            url: url,
            local: local,
            source: object["source"] as? String ?? ""
        )
    }
}

struct VideoHistoryItem: Identifiable, Equatable {
    let title: String
    let url: String
    var id: String { url + title }
}

/// HTTP client for the robot's own service on port 8765.
///
/// Everything is JSON. The session cookie comes from a form post to `/login`
/// with `pw`. Only music, video and settings are used here; the camera
/// endpoints (`/live`, `/cam`, `/camfeed`, `/snap`, `/shot`) are deliberately
/// never called so the homecam RTC session keeps the camera to itself.
final class RobotWebAPI {
    private let base: String
    private let session: URLSession
    /// 【2026-12-10】记下最后一次密码：会话被机器人进程重启清掉后（8765 的会话表在内存里），
    /// 每个请求都会 401；有密码就能自动重登一次并重试，用户不用手动重启 App。
    private var lastPassword: String?

    init(host: String, port: Int) {
        base = "http://\(host):\(port)"
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = HTTPCookieStorage.shared
        config.httpShouldSetCookies = true
        // 【4.9.315】15 → 45 秒：网易云/NAS 搜索经机器人跨网中转，慢的时候超过 15 秒，
        // 以前 IPA 先报「请求超时」而机器人其实还在查。
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 90
        session = URLSession(configuration: config)
    }

    func login(password: String) async throws -> [String: Any] {
        lastPassword = password
        let form = "pw=" + (password.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        return try await send(base + "/login", method: "POST", body: Data(form.utf8), retryOn401: false)
    }

    func get(_ path: String, query: [String: String] = [:]) async throws -> [String: Any] {
        try await send(url(path, query), method: "GET", body: nil)
    }

    func post(
        _ path: String,
        query: [String: String] = [:],
        form: [String: String] = [:]
    ) async throws -> [String: Any] {
        let body = form
            .map { key, value in
                "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")"
            }
            .joined(separator: "&")
        return try await send(url(path, query), method: "POST", body: Data(body.utf8))
    }

    /// Raw body, for the map picture which is a JPEG, not JSON.
    func data(_ path: String, query: [String: String] = [:]) async throws -> Data {
        guard let url = URL(string: url(path, query)) else { throw WebError("地址无效：\(path)") }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let (body, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw WebError("没有响应") }
        guard http.statusCode == 200 else { throw WebError("HTTP \(http.statusCode)") }
        return body
    }

    private func url(_ path: String, _ query: [String: String]) -> String {
        guard !query.isEmpty else { return base + path }
        let items = query.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")"
        }
        return base + path + "?" + items.joined(separator: "&")
    }

    private func send(
        _ text: String,
        method: String,
        body: Data?,
        retryOn401: Bool = true
    ) async throws -> [String: Any] {
        guard let url = URL(string: text) else { throw WebError("地址无效：\(text)") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue(
                "application/x-www-form-urlencoded; charset=utf-8",
                forHTTPHeaderField: "Content-Type"
            )
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw WebError("没有响应") }

        // 401 = 机器人那边的会话没了（它重启过，或者被挤出 8 个上限）。
        // 用记住的密码重登一次，再把原请求重发一次；只重试一次，避免死循环。
        if http.statusCode == 401 {
            if retryOn401, let pw = lastPassword {
                if let r = try? await login(password: pw), (r["ok"] as? Bool) == true {
                    return try await send(text, method: method, body: body, retryOn401: false)
                }
                throw WebError("登录已失效，自动重登没成功（密码错了，或被机器人临时锁定）", status: 401)
            }
            throw WebError("机器人服务需要重新登录", status: 401)
        }

        guard http.statusCode == 200 else {
            // 把机器人返回的 JSON 里的中文 msg 带出来：429=密码连续输错被临时锁定，
            // 而不是笼统的 "HTTP 429"（看不出是密码问题还是网络问题）
            var serverMsg: String?
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                serverMsg = obj["msg"] as? String
            }
            if http.statusCode == 429 {
                throw WebError(serverMsg ?? "密码错误次数过多，请 5 分钟后再试", status: 429)
            }
            throw WebError(serverMsg ?? "机器人返回错误 HTTP \(http.statusCode)", status: http.statusCode)
        }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return object
        }
        throw WebError("返回不是 JSON")
    }
}
