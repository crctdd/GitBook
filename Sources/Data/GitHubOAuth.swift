import CryptoKit
import Foundation

struct GitHubCredential: Codable, Sendable {
    let accessToken: String
    var refreshToken: String?
    var expiration: Date?
    var cacheScope: UUID?
    var webGrant: Bool?  // nil for existing device authorizations

    static func stored(_ data: Data) -> Self? {
        if let credential = try? JSONDecoder().decode(Self.self, from: data) { return credential }
        // Version 1.0 stored the access token alone in the same Keychain item.
        guard let legacy = String(data: data, encoding: .utf8), !legacy.isEmpty,
            legacy.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
        else { return nil }
        return Self(accessToken: legacy)
    }
}

struct GitHubOAuth: Sendable {
    static let live = Self(
        clientSecret: bundledValue("GitBookOAuth", extension: "dat"),
        clientID: bundledValue("GitBookOAuthClientID", extension: "txt") ?? ""
    )

    private static func bundledValue(_ name: String, extension ext: String) -> String? {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext) else { return nil }
        return (try? String(contentsOf: url, encoding: .utf8))?.nonempty
    }
    var clientSecret: String? = nil
    static let callback = "app.starleaf.explore://oauth/callback"
    static let scopes = "public_repo offline_access"

    struct WebSession: Sendable {
        let state: String
        let verifier: String
        let url: URL
        let expires: Date

        static func encode(_ bytes: Data) -> String {
            bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        private static func random() -> String {
            SymmetricKey(size: .bits256).withUnsafeBytes { encode(Data($0)) }
        }
        static func challenge(_ verifier: String) -> String {
            encode(Data(SHA256.hash(data: Data(verifier.utf8))))
        }
        init(clientID: String) throws {
            state = Self.random()
            verifier = Self.random()
            expires = Date().addingTimeInterval(600)
            var parts = URLComponents(string: "https://github.com/login/oauth/authorize")!
            parts.queryItems = [
                .init(name: "client_id", value: clientID),
                .init(name: "redirect_uri", value: GitHubOAuth.callback),
                .init(name: "scope", value: GitHubOAuth.scopes),
                .init(name: "state", value: state),
                .init(name: "code_challenge", value: Self.challenge(verifier)),
                .init(name: "code_challenge_method", value: "S256"),
            ]
            guard let target = parts.url else { throw ServiceError("无法生成授权链接。") }
            url = target
        }
        func validate(_ url: URL) throws -> String {
            let invalid = ServiceError("授权回调校验失败，请重新登录。")
            guard expires > Date(), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                throw invalid
            }
            let query = parts.queryItems ?? []
            parts.query = nil
            guard parts.string == GitHubOAuth.callback else { throw invalid }
            func field(_ name: String) throws -> String? {
                let matches = query.filter { $0.name == name }
                guard matches.count <= 1 else { throw invalid }
                return matches.first?.value
            }
            guard try field("state") == state else { throw invalid }
            if query.contains(where: { $0.name == "error" }) {
                throw ServiceError("GitHub 未授予权限，可重新登录或使用设备授权。")
            }
            guard let code = try field("code")?.nonempty else { throw invalid }
            return code
        }
    }
    func webSession() throws -> WebSession {
        guard !clientID.isEmpty else { throw Self.unconfigured }
        guard clientSecret?.nonempty != nil else { throw Self.noSecret }
        return try WebSession(clientID: clientID)
    }
    private static let unconfigured = ServiceError("此版本未配置 GitHub 授权。你仍可浏览公开项目和使用本机收藏。")
    private static let noSecret = ServiceError("此安装包未配置网页登录，请展开「设备授权」登录。")
    func exchange(_ url: URL, session: WebSession) async throws -> GitHubCredential {
        let code = try session.validate(url)
        guard let clientSecret, !clientSecret.isEmpty else { throw Self.noSecret }
        let response = try await post(
            "oauth/access_token",
            [
                "code": code, "code_verifier": session.verifier, "redirect_uri": Self.callback,
                "client_secret": clientSecret,
            ])
        return try credential(response, web: true)
    }
    static let verificationURL = URL(string: "https://github.com/login/device")!

    struct Challenge: Sendable {
        let userCode: String
        let expiration: Date
        let interval: Int
        fileprivate let deviceCode: String
    }
    private struct Response: Decodable {
        var device_code: String?
        var user_code: String?
        var verification_uri: String?
        var expires_in: Int?
        var interval: Int?
        var access_token: String?
        var refresh_token: String?
        var error: String?
    }
    let clientID: String
    var send: @Sendable (URLRequest) async throws -> Data = { request in
        let bytes: Data
        let response: URLResponse
        do {
            (bytes, response) = try await session.data(for: request)
        } catch let error as URLError where [
            .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
            .serverCertificateHasBadDate, .serverCertificateNotYetValid,
        ].contains(error.code) {
            throw ServiceError("无法与 GitHub 建立安全连接。请检查系统时间，或在代理中将 github.com 排除出 HTTPS 解密。")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 || status == 400 else {
            throw ServiceError(
                "GitHub 暂时无法处理授权（\(status)）。", temporary: status >= 500 || status == 408 || status == 429)
        }
        return bytes
    }
    var wait: @Sendable (Int) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0) * 1_000_000_000) }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private func post(_ path: String, _ fields: [String: String]) async throws -> Response {
        guard !clientID.isEmpty else { throw Self.unconfigured }
        var request = URLRequest(url: URL(string: "https://github.com/login/" + path)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("GitBook-iOS", forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONEncoder().encode(fields.merging(["client_id": clientID]) { $1 })
        try Task.checkCancellation()
        let bytes = try await send(request)
        try Task.checkCancellation()
        let response = try JSONDecoder().decode(Response.self, from: bytes)
        switch response.error {
        case nil, "authorization_pending", "slow_down": return response
        case "request_failed":
            throw ServiceError("GitHub 暂时无法处理授权，请稍后再试。", temporary: true)
        case "access_denied": throw ServiceError("已取消 GitHub 授权。")
        case "expired_token", "incorrect_device_code": throw Self.expired
        case "bad_refresh_token": throw ServiceError("GitHub 授权已过期，请在「我的」中重新授权。")
        case "bad_verification_code", "redirect_uri_mismatch", "incorrect_client_credentials":
            throw ServiceError("GitHub 无法完成登录，请重新授权或改用设备授权。")
        case "device_flow_disabled":
            throw ServiceError("GitHub 应用尚未启用设备授权。")
        default: throw ServiceError("GitHub 授权失败，请重试。")
        }
    }

    private static let expired = ServiceError("授权码已过期，请重新发起授权。")

    func begin() async throws -> Challenge {
        let fields = ["scope": Self.scopes]
        let response: Response
        do {
            response = try await post("device/code", fields)
        } catch where error.temporaryLoginFailure {
            try Task.checkCancellation()
            try await wait(2)
            response = try await post("device/code", fields)
        }
        guard response.verification_uri == Self.verificationURL.absoluteString,
            let device = response.device_code, !device.isEmpty,
            let code = response.user_code, !code.isEmpty, code.count <= 16,
            code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
            let lifetime = response.expires_in, lifetime > 0
        else { throw ServiceError("未能获取有效的 GitHub 授权码，请重试。") }
        return Challenge(
            userCode: code, expiration: Date().addingTimeInterval(Double(lifetime)),
            interval: max(response.interval ?? 5, 1), deviceCode: device)
    }

    func authorize(
        _ challenge: Challenge,
        isBackground: @MainActor @Sendable () -> Bool = { false },
        connectionChanged: @MainActor @Sendable (Bool) -> Void = { _ in }
    ) async throws -> GitHubCredential {
        var interval = challenge.interval
        var failures = 0
        while challenge.expiration > Date() {
            // Keep GitHub's minimum interval even on foreground transitions and manual retries.
            try await wait(max(interval, failures == 0 ? 0 : min(30, failures * 5)))
            try Task.checkCancellation()
            guard challenge.expiration > Date() else { break }
            if await isBackground() { continue }
            do {
                let response = try await post(
                    "oauth/access_token",
                    [
                        "device_code": challenge.deviceCode,
                        "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                    ])
                if failures > 0 { await connectionChanged(true) }
                failures = 0
                switch response.error {
                case "authorization_pending": continue
                case "slow_down": interval = max(interval + 5, response.interval ?? 0)
                default: return try credential(response)
                }
            } catch {
                try Task.checkCancellation()
                guard error.temporaryLoginFailure else { throw error }
                failures += 1
                if failures == 1 { await connectionChanged(false) }
            }
        }
        throw Self.expired
    }

    func refresh(_ token: String, web: Bool = false) async throws -> GitHubCredential {
        var fields = ["grant_type": "refresh_token", "refresh_token": token]
        if web {
            guard let clientSecret = clientSecret?.nonempty else { throw Self.noSecret }
            fields["client_secret"] = clientSecret
        }
        return try credential(await post("oauth/access_token", fields), web: web)
    }

    private func credential(_ response: Response, web: Bool = false) throws -> GitHubCredential {
        guard let access = response.access_token, !access.isEmpty else {
            throw ServiceError("未能完成 GitHub 授权，请重试。")
        }
        return GitHubCredential(
            accessToken: access, refreshToken: response.refresh_token,
            expiration: response.expires_in.map { Date().addingTimeInterval(Double($0)) }, webGrant: web ? true : nil)
    }
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

extension Error {
    var temporaryLoginFailure: Bool {
        if let error = self as? ServiceError { return error.temporary }
        guard let error = self as? URLError else { return false }
        switch error.code {
        case .cancelled, .networkConnectionLost, .notConnectedToInternet, .timedOut,
            .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .dataNotAllowed,
            .internationalRoamingOff, .callIsActive, .backgroundSessionWasDisconnected:
            return true
        default: return false
        }
    }
}
