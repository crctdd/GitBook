import Foundation
import Combine

struct LibraryData: Codable {
    var liked: [String] = []
    var saved: [String] = []
    var followed: [String] = []
    var history: [String] = []
    var notes: [String: String] = [:]
    var records: [String: Project] = [:]
    var recentQueries: [String] = []
    var channels = Story.channels
    var interests: [String] = []
    var account: Account? {
        didSet {
            if oldValue?.id != account?.id {
                githubFollowing = nil
                followingUpdated = nil
            }
        }
    }
    // nil means the first sync hasn't finished. An empty array is a verified empty list.
    var githubFollowing: [Account]?
    var followingUpdated: Date?
    var following: [Account] {
        let remote = account == nil ? [] : githubFollowing ?? []
        var seen = Set(remote.map(\.id))
        let local = followed.compactMap { name -> Account? in
            guard seen.insert(name.lowercased()).inserted else { return nil }
            let repo = records.values.first { $0.author.lowercased() == name.lowercased() }
            return repo?.owner ?? Account(login: repo?.author ?? name)
        }
        return local + remote
    }
    func followsOnGitHub(_ name: String) -> Bool {
        account != nil && githubFollowing?.contains { $0.id == name.lowercased() } == true
    }
    var rememberHistory = true

    mutating func update(_ project: Project) {
        if project.stargazers_count != nil || records[project.id] == nil { records[project.id] = project }
    }
    mutating func visit(_ project: Project) {
        if rememberHistory {
            history = Array(([project.id] + history).unique().prefix(200))
            update(project)
        }
    }
    mutating func toggle(_ key: WritableKeyPath<LibraryData, [String]>, _ id: String, for project: Project) {
        if self[keyPath: key].contains(id) {
            self[keyPath: key].removeAll { $0 == id }
        } else {
            self[keyPath: key].insert(id, at: 0)
        }
        update(project)
    }
    mutating func trimRecords() {
        let keep = Set(liked + saved + history + Array(notes.keys))
        records = records.filter { keep.contains($0.key) || followed.contains($0.value.author.lowercased()) }
    }
    func projects(_ ids: [String]) -> [Project] { ids.compactMap { records[$0] ?? Story.lookup[$0]?.project } }
    func follows(_ project: Project) -> Bool { followed.contains(project.author.lowercased()) }
    func suggestions(_ channel: String) -> [Project] {
        let pool = Story.projects
        if channel != "推荐" { return pool.filter { $0.tags.contains(channel) } }
        guard !interests.isEmpty else { return pool }
        let preferred = pool.filter { !Set($0.tags).isDisjoint(with: interests) }
        return (preferred + pool).distinct()
    }
}

@MainActor
final class Library: ObservableObject {
    @Published private(set) var data = LibraryData()
    @Published var failure: String?
    @Published private(set) var syncingFollowing = false
    @Published private(set) var followingError: String?
    @Published private(set) var connectionID = UUID()
    private let fetchFollowing: @Sendable () async throws -> [Account]
    private let file: URL
    private var readFailed = false
    @Published private(set) var changesID = UUID()
    func didChangeStar(_ project: Project) {
        changesID = UUID()
        edit { $0.update(project) }
    }
    init(
        file: URL? = nil,
        fetchFollowing: @escaping @Sendable () async throws -> [Account] = { try await GitHub.shared.following() }
    ) {
        self.fetchFollowing = fetchFollowing
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.file = file ?? folder.appendingPathComponent("library.json")
        do {
            try FileManager.default.createDirectory(
                at: self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: self.file.path) {
                data = try JSONDecoder().decode(LibraryData.self, from: Data(contentsOf: self.file))
            }
        } catch {
            readFailed = true
            failure = "本地资料暂时无法读取。为保护原有内容，请解锁后重新打开应用。"
        }
    }
    @discardableResult
    func edit(_ action: (inout LibraryData) -> Void) -> Bool {
        guard !readFailed else {
            failure = "资料只读，请重新打开应用。"
            return false
        }
        var copy = data
        action(&copy)
        copy.trimRecords()
        do {
            try JSONEncoder().encode(copy).write(to: file, options: [.atomic, .completeFileProtection])
            if data.account != copy.account {
                connectionID = UUID()
                changesID = UUID()
                followingError = nil
                syncingFollowing = false
            }
            data = copy
            return true
        } catch {
            failure = "保存失败，请检查设备剩余空间。"
            return false
        }
    }
    func syncFollowing(automatic: Bool = false) async {
        if automatic, let last = data.followingUpdated, data.githubFollowing != nil,
            (0..<3600).contains(Date().timeIntervalSince(last))
        {
            return
        }
        guard data.account != nil, !syncingFollowing else { return }
        let id = connectionID
        syncingFollowing = true
        followingError = nil
        defer { if id == connectionID { syncingFollowing = false } }
        do {
            let accounts = try await FetchPolicy.refresh { try await self.fetchFollowing() }
            guard id == connectionID, !Task.isCancelled else { return }
            if !edit({
                $0.githubFollowing = accounts
                $0.followingUpdated = Date()
            }) {
                followingError = "无法保存 GitHub 关注列表。"
            }
        } catch {
            if id == connectionID && !Task.isCancelled { followingError = error.userMessage }
        }
    }

    func like(_ p: Project) { edit { $0.toggle(\.liked, p.id, for: p) } }
    func save(_ p: Project) { edit { $0.toggle(\.saved, p.id, for: p) } }
    func follow(_ p: Project) { edit { $0.toggle(\.followed, p.author.lowercased(), for: p) } }
}

@MainActor
final class Results: ObservableObject {
    @Published private(set) var items: [Project] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var more = false
    private var page = 0
    private var source = ""
    private var order = ""
    private var revision = UUID()

    typealias Fetch = @MainActor (String, String, Int) async throws -> [Project]
    private let fetch: Fetch

    private var usesAPI = true
    @Published private(set) var pending: [Project]?
    private var lastCheck: Date?
    private let clock: @MainActor () -> Date
    private var guardFirst = false
    var offset: CGFloat = 0
    convenience init(fetch: @escaping Fetch) { self.init(clock: { Date() }, fetch: fetch) }
    init(clock: @escaping @MainActor () -> Date = { Date() }, fetch: Fetch? = nil) {
        self.clock = clock
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--pagination-fixture") {
                usesAPI = false
                let fixture = PaginationFixture()
                self.fetch = { _, _, page in try await fixture.fetch(page) }
                return
            }
        #endif
        usesAPI = fetch == nil
        self.fetch = fetch ?? { try await GitHub.shared.search($0, sort: $1, page: $2) }
    }

    private var retryPage: Int?
    @Published private(set) var receivedFirstPage = false

    func applyPending() {
        guard let pending else { return }
        revision = UUID()
        items = pending.distinct()
        more = pending.count == 24
        page = 1
        loading = false
        error = nil
        retryPage = nil
        self.pending = nil
        offset = 0
    }
    func start(_ query: String, sort: String = "", immediately: Bool = true, keepPosition: Bool = false) async {
        guard !Task.isCancelled else { return }
        let same = source == query && order == sort && !query.isEmpty
        if same && keepPosition {
            if loading || error != nil { return }
            let age = FetchPolicy.lifetime("search/repositories", query: ["q": query])
            if let lastCheck, clock().timeIntervalSince(lastCheck) < age { return }
        }
        revision = UUID()
        guardFirst = keepPosition && same && !items.isEmpty
        if !same {
            pending = nil
            lastCheck = nil
            offset = 0
            source = query
            order = sort
            page = 0
            items = []
            receivedFirstPage = false
            more = !query.isEmpty
        }
        error = nil
        retryPage = nil
        loading = false
        if (immediately || guardFirst) && !query.isEmpty { await load(1) }
    }

    func next() async {
        guard !loading, more || retryPage != nil else { return }
        await load(retryPage ?? (page + 1))
    }

    private func load(_ requested: Int) async {
        let tag = revision
        loading = true
        error = nil
        retryPage = nil
        defer { if tag == revision { loading = false } }
        do {
            if requested == 1, usesAPI, items.isEmpty, FetchPolicy.mode == .normal {
                let q = source
                let ordering = order
                let cached = try? await FetchPolicy.$mode.withValue(.cached) {
                    try await GitHub.shared.search(q, sort: ordering, page: 1)
                }
                guard tag == revision, !Task.isCancelled else { return }
                if let cached, !cached.isEmpty {
                    items = cached.distinct()
                    receivedFirstPage = true
                    more = cached.count == 24
                    page = 1
                    guardFirst = true
                }
            }
            let result = try await fetch(source, order, requested)
            guard tag == revision, !Task.isCancelled else { return }
            receivedFirstPage = true
            if requested == 1 {
                // An empty refresh must not discard a previously loaded list or its cursor.
                guard !result.isEmpty || items.isEmpty else { return }
                lastCheck = clock()
                if guardFirst && !items.isEmpty {
                    if result.map(\.id) != items.prefix(result.count).map(\.id) || result.count < min(24, items.count)
                    {
                        pending = result
                    } else {
                        pending = nil
                        if !items.starts(with: result) { items.replaceSubrange(0..<result.count, with: result) }
                    }
                    return
                }
                pending = nil
                let refreshed = result.distinct()
                if items != refreshed { items = refreshed }
            } else {
                var seen = Set(items.map(\.id))
                let additions = result.filter { seen.insert($0.id).inserted }
                if !additions.isEmpty { items.append(contentsOf: additions) }
            }
            page = requested
            more = result.count == 24 && page < 41
        } catch {
            guard tag == revision, !Task.isCancelled else { return }
            receivedFirstPage = true
            retryPage = requested
            self.error = error.userMessage
        }
    }
}
