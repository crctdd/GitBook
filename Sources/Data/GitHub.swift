import Foundation
import Security

struct ServiceError: LocalizedError {
    let errorDescription: String?
    let temporary: Bool
    init(_ text: String, temporary: Bool = false) {
        errorDescription = text
        self.temporary = temporary
    }
}

enum Vault {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.starleaf.github",
            kSecAttrAccount as String: "token",
        ]
    }
    static func load() -> GitHubCredential? {
        var key = query
        key[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(key as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data
        else { return nil }
        return GitHubCredential.stored(data)
    }
    static func set(_ token: GitHubCredential?) throws {
        let status: OSStatus
        if let token {
            let values: [String: Any] = [
                kSecValueData as String: try JSONEncoder().encode(token),
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ]
            let change = SecItemUpdate(query as CFDictionary, values as CFDictionary)
            status =
                change == errSecItemNotFound
                ? SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil) : change
        } else {
            status = SecItemDelete(query as CFDictionary)
            if status == errSecItemNotFound { return }
        }
        guard status == errSecSuccess else { throw ServiceError("钥匙串不可用，请解锁设备后重试。") }
    }
}

actor GitHub {
    private let session: URLSession
    private let cache: ResponseCache
    private var summaries = [String: (Project, Date)]()
    private func remember(_ projects: [Project]) {
        if summaries.count > 600 { summaries.removeAll() }
        for repo in projects where repo.private != true {
            summaries[repo.id] = (repo, Date())
        }
    }
    func recent(_ id: String) -> Project? {
        guard let (repo, date) = summaries[id.lowercased()], Date().timeIntervalSince(date) < 1800 else { return nil }
        return repo
    }
    func clearCache() async {
        summaries = [:]
        await cache.clear()
    }
    private var credential: GitHubCredential?
    private var refreshTask: Task<GitHubCredential, Error>?
    private var sessionID = UUID()
    private let oauth: GitHubOAuth
    private let save: @Sendable (GitHubCredential?) throws -> Void
    static let shared = GitHub()
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 16
        config.timeoutIntervalForResource = 36
        config.httpShouldSetCookies = false
        config.urlCache = nil
        cache = .api
        session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        credential = Vault.load()
        oauth = .live
        save = Vault.set
    }

    #if DEBUG
        init(testSession: URLSession, testToken: String?, cache: ResponseCache = ResponseCache()) {
            self.cache = cache
            session = testSession
            credential = testToken.map { GitHubCredential(accessToken: $0) }
            oauth = .live
            save = { _ in }
        }

        init(
            testSession: URLSession, oauth: GitHubOAuth, stored: GitHubCredential?,
            save: @escaping @Sendable (GitHubCredential?) throws -> Void
        ) {
            session = testSession
            credential = stored
            cache = ResponseCache()
            self.oauth = oauth
            self.save = save
        }
    #endif

    // GitHub rotates refresh tokens. Concurrent API requests must share a single refresh.
    private func accessToken() async throws -> String? {
        guard let credential else { return nil }
        guard let expiry = credential.expiration, expiry.timeIntervalSinceNow < 60 else {
            return credential.accessToken
        }
        guard let refresh = credential.refreshToken else {
            throw ServiceError("GitHub 授权已过期，请在「我的」中重新授权。")
        }
        let id = sessionID
        if let refreshTask {
            let fresh = try await refreshTask.value
            guard id == sessionID else { throw CancellationError() }
            return fresh.accessToken
        }
        let task = Task {
            var fresh = try await oauth.refresh(refresh, web: credential.webGrant == true)
            fresh.cacheScope = credential.cacheScope ?? UUID()
            guard id == sessionID else { throw CancellationError() }
            try save(fresh)
            self.credential = fresh
            return fresh
        }
        refreshTask = task
        defer { if sessionID == id { refreshTask = nil } }
        let fresh = try await task.value
        guard id == sessionID else { throw CancellationError() }
        return fresh.accessToken
    }

    private func request(
        _ path: String, query: [String: String] = [:], method: String = "GET",
        body: Data? = nil, raw: Bool = false, allow404: Bool = false,
        credential: String? = nil, version: String? = nil
    ) async throws -> (Data, Int) {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.path = "/" + path
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { .init(name: $0.key, value: $0.value) }
        }
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw ServiceError("仓库地址无效。") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("GitBook-iOS", forHTTPHeaderField: "User-Agent")
        request.setValue(
            raw ? "application/vnd.github.raw+json" : "application/vnd.github+json", forHTTPHeaderField: "Accept")
        let identity = sessionID
        let key: String?
        if let credential {
            key = credential
        } else if FetchPolicy.mode == .cached {
            key = self.credential?.accessToken
        } else {
            key = try await accessToken()
        }
        guard identity == sessionID else { throw CancellationError() }
        if let key {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let data: Data
        let code: Int
        if credential != nil {
            // Always verify new grants directly. Never use another login's profile or budget.
            let (result, response) = try await session.data(for: request)
            data = result
            code = (response as? HTTPURLResponse)?.statusCode ?? 0
        } else {
            let scope = self.credential?.cacheScope?.uuidString ?? key.map(ResponseCache.hash) ?? "guest"
            (data, code) = try await cache.load(
                request, session: session, scope: scope + "|" + (version ?? ""),
                ttl: FetchPolicy.lifetime(path, query: query), group: ResponseCache.group(path), allow404: allow404)
        }
        guard identity == sessionID else { throw CancellationError() }
        try Task.checkCancellation()
        switch code {
        case 200..<300: return (data, code)
        case 404 where allow404: return (data, code)
        case 404: throw ServiceError("找不到内容，可能已移除或没有访问权限。")
        case 401: throw ServiceError("GitHub 授权已失效，请在「我的」中重新授权。")
        case 403, 429:
            if code == 429 {
                throw ServiceError("已达到 GitHub 请求上限，请稍后再试或连接账号。")
            }
            throw ServiceError("GitHub 拒绝了请求，请检查账号权限或稍后重试。")
        case 422: throw ServiceError("GitHub 无法处理此次请求，请检查输入。")
        default: throw ServiceError("GitHub 暂时不可用（\(code)）。", temporary: code >= 500 || code == 408)
        }
    }

    func get<T: Decodable & Sendable>(_ path: String, _ query: [String: String] = [:]) async throws -> T {
        let (data, _) = try await request(path, query: query)
        return try JSONDecoder().decode(T.self, from: data)
    }
    func connect(_ value: GitHubCredential) async throws -> Account {
        let id = sessionID
        let (data, _) = try await request("user", credential: value.accessToken)
        let account = try JSONDecoder().decode(Account.self, from: data)
        try Task.checkCancellation()
        guard id == sessionID else { throw CancellationError() }
        var grant = value
        grant.cacheScope = UUID()
        try await replaceCredential(grant)
        return account
    }
    func disconnect() async throws {
        try await replaceCredential(nil)
    }

    private func replaceCredential(_ newValue: GitHubCredential?) async throws {
        try save(newValue)
        sessionID = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        credential = newValue
        summaries = [:]
        await cache.clear(accountChanged: true)
    }
    func search(_ query: String, sort: String = "", page: Int = 1, size: Int = 24) async throws -> [Project] {
        struct Results: Decodable { let items: [Project] }
        var args = ["q": query + " is:public", "per_page": "\(size)", "page": "\(page)"]
        if !sort.isEmpty { args["sort"] = sort }
        let result: Results = try await get("search/repositories", args)
        if FetchPolicy.mode != .cached { remember(result.items) }
        return result.items
    }
    func following() async throws -> [Account] {
        guard credential != nil else { throw ServiceError("请重新授权 GitHub 以同步关注。") }
        let id = sessionID
        var page = 1
        var accounts = [Account]()
        var seen = Set<String>()
        while true {
            try Task.checkCancellation()
            let batch: [Account] = try await get("user/following", ["per_page": "100", "page": String(page)])
            guard id == sessionID else { throw CancellationError() }
            let new = batch.filter { seen.insert($0.id).inserted }
            accounts.append(contentsOf: new)
            guard batch.count == 100 else { return accounts }
            guard !new.isEmpty else { throw ServiceError("关注列表未能完整加载，请稍后重试。") }
            page += 1
        }
    }

    func repo(_ slug: String) async throws -> Project {
        guard let name = Project.parse(slug) else { throw ServiceError("请输入 GitHub 仓库链接或 作者/仓库名。") }
        let value: Project = try await get("repos/\(name)")
        if let (old, _) = summaries[value.id], old.pushed_at != value.pushed_at {
            await cache.invalidate("files-" + ResponseCache.hash(value.id) + "-")
        }
        remember([value])
        return value
    }
    func star(_ project: Project, change: Bool? = nil) async throws -> Bool {
        guard credential != nil else { throw ServiceError("请先连接 GitHub。") }
        let method = change.map { $0 ? "PUT" : "DELETE" } ?? "GET"
        let (_, code) = try await request(
            "user/starred/\(project.full_name)", method: method, body: change == true ? Data() : nil,
            allow404: change == nil)
        if change != nil {
            let digest = ResponseCache.hash(project.id)
            summaries[project.id] = nil
            await cache.invalidate("star-" + digest + "-")
            await cache.invalidate("repo-" + digest + "-")
            await cache.invalidate("starlist-")
        }
        return change ?? (code == 204)
    }
    func reply(_ text: String, to issue: Issue, in project: Project) async throws -> Comment {
        guard credential != nil else { throw ServiceError("请先连接 GitHub。") }
        let data = try JSONEncoder().encode(["body": text])
        let (result, _) = try await request(
            "repos/\(project.full_name)/issues/\(issue.number)/comments", method: "POST", body: data)
        await cache.invalidate("issues-" + ResponseCache.hash(project.id) + "-")
        return try JSONDecoder().decode(Comment.self, from: result)
    }
    func file(_ project: Project, path: String? = nil) async throws -> Data {
        let suffix = path.map { "contents/\($0)" } ?? "readme"
        return try await request("repos/\(project.full_name)/\(suffix)", raw: true, version: project.pushed_at).0
    }
    func trend(_ days: Int) async throws -> [Trend] {
        guard [1, 3, 7].contains(days) else { throw ServiceError("时间范围无效。") }
        let sql = """
            WITH (SELECT max(created_at) FROM github_events WHERE event_type='WatchEvent') AS cutoff
            SELECT repo_name, toUInt32(count()) AS growth,toString(cutoff) AS asof FROM github_events
            WHERE event_type='WatchEvent' AND created_at > cutoff - INTERVAL \(days) DAY
            GROUP BY repo_name ORDER BY growth DESC, repo_name LIMIT 30 FORMAT JSON
            """
        var url = URLComponents(string: "https://play.clickhouse.com/")!
        url.queryItems = [.init(name: "user", value: "play"), .init(name: "query", value: sql)]
        let (data, status) = try await cache.load(
            URLRequest(url: url.url!), session: session, scope: "trend",
            ttl: days == 1 ? 900 : 1800, kind: .trend)
        guard status == 200 else { throw ServiceError("暂时无法获取涨星统计。") }
        let result = try JSONDecoder().decode(Trend.Page.self, from: data).data
        guard !result.isEmpty else { throw ServiceError("暂无统计。") }
        return result.filter { Project.parse($0.repo_name) != nil }
    }
}

extension Error {
    var userMessage: String {
        if let error = self as? ServiceError { return error.localizedDescription }
        if self is DecodingError { return "暂时无法读取返回的数据，请稍后重试。" }
        if self is URLError { return "网络连接失败，请稍后再试。" }
        return localizedDescription
    }
}
