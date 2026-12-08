import Foundation

/// REST client for the fake cloud.
///
/// Node `server.js` on :443 reverse-proxies everything except `/socket.io/`
/// to Python `mock_all.py` on :8443. This type never talks to port 8765.
///
/// Login request shape: `mock_all.py` `route()` matches `/api/user/login` and
/// returns the fixed identity without reading the body. The form below only
/// identifies the caller in the fake-cloud log. It is not ASUS production auth.
struct FakeCloudAPI {
    let endpoint: CloudEndpoint
    let trustSelfSigned: Bool

    func login() async throws -> LoginSession {
        let url = try endpoint.url(path: "/api/user/login")
        let body = formBody([
            ("email", FakeCloudIdentity.email),
            ("cus_id", FakeCloudIdentity.cusId),
        ])
        let result = try await send(url: url, method: "POST", body: body, contentType: "application/x-www-form-urlencoded; charset=utf-8", ticket: nil)
        try result.requireOK()
        let decoded = try decode(LoginResponse.self, from: result)
        guard decoded.status.uppercased() == "OK" else {
            throw CloudError("登录被拒绝：\(result.preview)")
        }
        return LoginSession(
            cusId: decoded.cusId,
            ticket: decoded.ticket,
            email: decoded.email ?? FakeCloudIdentity.email,
            raw: result.preview
        )
    }

    /// Phone-side RTC registration. The communicator package name is intentionally
    /// absent so the mock returns the user cusId, not the robot cusId.
    func registerRtc(ticket: String) async throws -> RtcRegistration {
        let url = try endpoint.url(path: "/api/RtcUids/register")
        let result = try await send(
            url: url,
            method: "POST",
            body: Data("{}".utf8),
            contentType: "application/json",
            ticket: ticket
        )
        try result.requireOK()
        return try decode(RtcRegistration.self, from: result)
    }

    func listRobots(ticket: String) async throws -> [RobotRecord] {
        let url = try endpoint.url(path: "/api/user/listrobot")
        let result = try await send(url: url, method: "GET", body: nil, contentType: nil, ticket: ticket)
        try result.requireOK()
        return try decode([RobotRecord].self, from: result)
    }

    /// `/api/user/{cusId}` is a JSON array. The app reads `relationshipwithfamily[].robotuid`.
    func userProfile(cusId: String, ticket: String) async throws -> ProfileSummary {
        let url = try endpoint.url(path: "/api/user/\(cusId)")
        let result = try await send(url: url, method: "GET", body: nil, contentType: nil, ticket: ticket)
        try result.requireOK()
        return try ProfileSummary(data: result.body, preview: result.preview)
    }

    private func send(
        url: URL,
        method: String,
        body: Data?,
        contentType: String?,
        ticket: String?
    ) async throws -> HTTPResult {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("ZenboHomecam/0.1 (iOS; phase1)", forHTTPHeaderField: "User-Agent")
        if let contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        if let ticket {
            request.setValue("Ticket=\(ticket)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body

        let delegate = ServerTrustDelegate(trustSelfSigned: trustSelfSigned)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw CloudError("\(method) \(url.path) 没有 HTTP 响应")
            }
            return HTTPResult(method: method, path: url.path, status: http.statusCode, body: data)
        } catch let error as CloudError {
            throw error
        } catch {
            throw CloudError(Self.describe(error, url: url))
        }
    }

    static func describe(_ error: Error, url: URL) -> String {
        let ns = error as NSError
        switch ns.code {
        case NSURLErrorServerCertificateUntrusted,
             NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid,
             NSURLErrorSecureConnectionFailed:
            return "证书不被信任（\(url.host ?? "")）。打开「信任自签证书」，或把假云端 CA 装进 iPhone 并完全信任。"
        case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return "连不上 \(url.host ?? "")。确认假云端 443 已开，手机和电脑在同一局域网。用域名时还要检查 DNS。"
        case NSURLErrorTimedOut:
            return "连接 \(url.host ?? "") 超时。"
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
            return "网络不可用。"
        case NSURLErrorCancelled:
            return "已取消"
        default:
            return "网络错误 \(ns.code)：\(ns.localizedDescription)"
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from result: HTTPResult) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: result.body)
        } catch {
            throw CloudError("\(result.path) 的 JSON 对不上：\(result.preview)")
        }
    }

    private func formBody(_ fields: [(String, String)]) -> Data {
        let text = fields.map { key, value in
            "\(formEscape(key))=\(formEscape(value))"
        }.joined(separator: "&")
        return Data(text.utf8)
    }

    private func formEscape(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

struct LoginSession {
    var cusId: String
    var ticket: String
    var email: String
    var raw: String
}

struct LoginResponse: Decodable {
    let status: String
    let cusId: String
    let ticket: String
    let email: String?

    enum CodingKeys: String, CodingKey {
        case status
        case cusId = "cus_id"
        case ticket
        case email
    }
}

struct RtcRegistration: Decodable {
    let cusId: String
    let id: String
    let jwToken: String
}

struct RobotRecord: Decodable {
    let robotuid: String
    let nickname: String?
    let status: String?
}

struct ProfileSummary {
    let preview: String
    let robotUID: String?
    let robotNickname: String?

    init(data: Data, preview: String) throws {
        self.preview = preview
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw CloudError("用户资料不是 JSON 数组：\(preview)")
        }
        var uid: String?
        var nickname: String?
        for row in rows {
            guard let family = row["relationshipwithfamily"] as? [[String: Any]] else { continue }
            if let first = family.first, let robot = first["robotuid"] as? String, !robot.isEmpty {
                uid = robot
                nickname = first["nickname"] as? String
                break
            }
        }
        robotUID = uid
        robotNickname = nickname
    }
}

struct HTTPResult {
    let method: String
    let path: String
    let status: Int
    let body: Data

    var preview: String {
        let text = String(decoding: body, as: UTF8.self)
            .replacingOccurrences(of: "\n", with: " ")
        if text.count <= 220 { return text }
        return String(text.prefix(220)) + "…"
    }

    var headline: String { "\(method) \(path) → \(status) \(preview)" }

    func requireOK() throws {
        guard (200..<300).contains(status) else {
            throw CloudError(headline)
        }
    }
}
