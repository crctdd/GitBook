import CryptoKit
import Foundation
import ImageIO

@MainActor
final class CacheNotice: ObservableObject {
    static let shared = CacheNotice()
    @Published private(set) var text: String?
    private var last = Date.distantPast
    func display(_ message: String) {
        guard Date().timeIntervalSince(last) > 15 else { return }
        last = Date()
        text = message
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            text = nil
        }
    }
}

enum FetchPolicy {
    enum Mode: Sendable { case normal, manual, cached, optional }
    @TaskLocal static var mode: Mode = .normal
    nonisolated(nonsending) static func refresh<T>(_ action: nonisolated(nonsending) () async throws -> T)
        async rethrows -> T
    {
        try await $mode.withValue(.manual, operation: action)
    }

    static func lifetime(_ path: String, query: [String: String]) -> TimeInterval {
        if path == "search/repositories" {
            let q = query["q"] ?? ""
            if q.contains("created:>") || q.hasPrefix("stars:>100 ") { return 180 }
            if q.hasPrefix("stars:>10000 ") { return 7200 }
            if q.contains("user:") { return q.components(separatedBy: "user:").count > 2 ? 300 : 1800 }
            if q.contains("stars:>500 archived:false") { return q.hasPrefix("topic:") ? 900 : 1800 }
            return 600
        }
        if path == "user/following" { return 3600 }
        if path.hasPrefix("user/starred") { return 600 }
        if path.contains("/issues") { return 120 }
        if path.contains("/contents") || path.hasSuffix("/readme") { return 21600 }
        if path.hasSuffix("/commits") { return 300 }
        return 1800
    }
}

struct CacheReport: Sendable {
    var bytes = 0
    var requests = 0
    var hits = 0
    var merged = 0
    var unchanged = 0
    var throttled = 0
    var stale = 0
    var search: Int?
    var core: Int?
}

struct RateBudget: Sendable {
    var left: Int?
    var reset = Date.distantPast
    var blocked = Date.distantPast
    mutating func observe(_ response: HTTPURLResponse, now: Date, secondary: Bool) {
        func header(_ name: String) -> String? { response.value(forHTTPHeaderField: name) }
        if let remaining = header("x-ratelimit-remaining").flatMap(Int.init) {
            let time =
                header("x-ratelimit-reset").flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
                ?? now.addingTimeInterval(60)
            if time > reset || reset <= now {
                left = remaining
                reset = time
            } else if time == reset {
                left = min(left ?? remaining, remaining)
            }
            if remaining == 0 { blocked = max(blocked, time) }
        }
        if secondary || response.statusCode == 429 || header("retry-after") != nil {
            if let delay = header("retry-after").flatMap(Double.init) {
                blocked = max(blocked, now.addingTimeInterval(max(1, delay)))
            } else if blocked <= now {
                blocked = now.addingTimeInterval(60)
            }
        }
    }
    func remaining(_ now: Date) -> Int? { now < reset ? left : nil }
    func wait(_ now: Date) -> Int { max(0, Int(ceil(blocked.timeIntervalSince(now)))) }
}

// All file I/O stays off the main actor. No URLs, authentication headers or raw query text in file names.
actor ResponseCache {
    struct Entry: Codable, Sendable {
        let data: Data
        let status: Int
        var date: Date
        let etag: String?
        let modified: String?
    }
    struct Wire: Sendable {
        let data: Data
        let response: HTTPURLResponse
    }
    enum Kind { case api, image, trend }
    static let api = ResponseCache(folder: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("GitBook/api"), capacity: 50_000_000)
    static let images = ResponseCache(
        folder: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("GitBook/images"), capacity: 200_000_000, memory: 0)
    private let folder: URL?
    private let capacity: Int
    private let memory: Int
    private var inMemory: [String: Entry] = [:]
    private var memoryBytes = 0
    private var order: [String] = []
    private struct Flight {
        let id: UUID
        let task: Task<Wire, Error>
    }
    private var flights = [String: Flight]()
    private var budgets: [String: RateBudget] = [:]
    private var stats = CacheReport()
    private var sizes: [String: Int] = [:]
    private var scanned = false
    private var stamp: [String: Date] = [:]
    private var secondaryUntil = Date.distantPast
    private let clock: @Sendable () -> Date

    init(
        folder: URL? = nil, capacity: Int = 50_000_000, memory: Int = 15_000_000,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.folder = folder
        self.capacity = capacity
        self.memory = memory
        self.clock = clock
    }
    private func indexFiles() {
        guard let folder, !scanned else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fields: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let paths =
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(fields)))
            ?? []
        for path in paths where path.pathExtension == "cache" {
            let key = path.deletingPathExtension().lastPathComponent
            let info = try? path.resourceValues(forKeys: fields)
            sizes[key] = info?.fileSize ?? 0
            stamp[key] = info?.contentModificationDate ?? .distantPast
        }
        scanned = true
    }
    private func remember(_ entry: Entry, for key: String) {
        guard memory > 0, entry.data.count <= memory else { return }
        if let old = inMemory[key] { memoryBytes -= old.data.count }
        order.removeAll { $0 == key }
        order.append(key)
        inMemory[key] = entry
        memoryBytes += entry.data.count
        while memoryBytes > memory || order.count > 600 {
            let victim = order.removeFirst()
            memoryBytes -= inMemory.removeValue(forKey: victim)?.data.count ?? 0
        }
    }
    private func remove(_ key: String) {
        memoryBytes -= inMemory.removeValue(forKey: key)?.data.count ?? 0
        order.removeAll { $0 == key }
        sizes[key] = nil
        stamp[key] = nil
        if let folder { try? FileManager.default.removeItem(at: folder.appendingPathComponent(key + ".cache")) }
    }
    private func store(_ entry: Entry, for key: String) {
        remember(entry, for: key)
        guard let folder, entry.data.count <= capacity else { return }
        indexFiles()
        do {
            let file = folder.appendingPathComponent(key + ".cache")
            let data = try PropertyListEncoder().encode(entry)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            sizes[key] = data.count
            stamp[key] = clock()
            var total = sizes.values.reduce(0, +)
            if total > capacity {
                for victim in stamp.sorted(by: { $0.value < $1.value }) where total > capacity {
                    total -= sizes[victim.key] ?? 0
                    remove(victim.key)
                }
            }
        } catch { /* Caches can be purged by iOS. The response is still usable. */  }
    }
    private func entry(for key: String) -> Entry? {
        if let entry = inMemory[key] {
            remember(entry, for: key)
            stamp[key] = clock()
            return entry
        }
        guard let folder else { return nil }
        indexFiles()
        guard sizes[key] != nil else { return nil }
        let file = folder.appendingPathComponent(key + ".cache")
        guard let data = try? Data(contentsOf: file),
            let entry = try? PropertyListDecoder().decode(Entry.self, from: data)
        else {
            remove(key)
            return nil
        }
        stamp[key] = clock()
        remember(entry, for: key)
        return entry
    }
    func report() -> CacheReport {
        indexFiles()
        stats.bytes = sizes.values.reduce(0, +)
        stats.search = budgets["search"]?.remaining(clock())
        stats.core = budgets["core"]?.remaining(clock())
        return stats
    }
    func clear(accountChanged: Bool = false) {
        for flight in flights.values { flight.task.cancel() }
        flights = [:]
        inMemory = [:]
        memoryBytes = 0
        order = []
        if let folder { try? FileManager.default.removeItem(at: folder) }
        scanned = false
        sizes = [:]
        stamp = [:]
        if accountChanged {
            budgets = [:]
            secondaryUntil = .distantPast
            stats = CacheReport()
        }
    }
    func invalidate(_ prefix: String) {
        indexFiles()
        let keys = Set(inMemory.keys).union(sizes.keys).union(flights.keys)
        for key in keys where key.hasPrefix(prefix) {
            flights.removeValue(forKey: key)?.task.cancel()
            remove(key)
        }
    }
    static func hash(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func group(_ path: String) -> String {
        if path == "user/starred" { return "starlist-" }
        if path.hasPrefix("user/starred/") { return "star-" + hash(String(path.dropFirst(13)).lowercased()) + "-" }
        let parts = path.split(separator: "/")
        if parts.first == "repos", parts.count >= 3 {
            let repo = hash(parts[1...2].joined(separator: "/").lowercased())
            if parts.count == 3 { return "repo-" + repo + "-" }
            if parts[3] == "issues" { return "issues-" + repo + "-" }
            return "files-" + repo + "-"
        }
        return "read-"
    }
    private func fallback(_ cached: Entry, kind: Kind, wait: Int = 0) -> (Data, Int) {
        stats.stale += 1
        if self === Self.api && kind != .image && FetchPolicy.mode != .optional {
            let text = wait > 0 ? "正在显示缓存，约 \(wait) 秒后可刷新" : "暂时无法更新，正在显示缓存"
            Task { @MainActor in CacheNotice.shared.display(text) }
        }
        return (cached.data, cached.status)
    }
    private func limited(_ seconds: Int) -> ServiceError {
        let delay = seconds > 90 ? "约 \((seconds+59)/60) 分钟" : "\(max(1,seconds)) 秒"
        return ServiceError("GitHub 请求额度暂时受限，\(delay)后可重试。")
    }
    func load(
        _ request: URLRequest, session: URLSession, scope: String, ttl: TimeInterval,
        kind: Kind = .api, group: String = "read-", allow404: Bool = false,
        mode: FetchPolicy.Mode = FetchPolicy.mode
    ) async throws -> (Data, Int) {
        let url = request.url!
        let isRead = request.httpMethod == "GET" && ttl > 0
        let bucket = url.path == "/search/repositories" ? "search" : "core"
        let identity = scope + "|" + url.absoluteString + "|" + (request.value(forHTTPHeaderField: "Accept") ?? "")
        let key = group + (isRead ? Self.hash(identity) : UUID().uuidString)
        let time = clock()
        let old = isRead ? entry(for: key) : nil
        let age = old.map { time.timeIntervalSince($0.date) } ?? .infinity
        if let old, mode == .cached || (mode != .manual && (0..<ttl).contains(age)) {
            stats.hits += 1
            return (old.data, old.status)
        }
        if mode == .cached { throw URLError(.resourceUnavailable) }
        try Task.checkCancellation()
        let flight: Flight
        if let active = flights[key] {
            stats.merged += 1
            flight = active
        } else {
            if kind == .api {
                let budget = budgets[bucket] ?? RateBudget()
                let wait = max(budget.wait(time), Int(ceil(secondaryUntil.timeIntervalSince(time))))
                let left = budget.remaining(time) ?? Int.max
                let reduce = mode == .optional && left <= (bucket == "search" ? 14 : 50)
                let conserve = mode == .normal && left <= (bucket == "search" ? 5 : 15)
                if isRead, let old, mode != .manual, wait > 0 || reduce || conserve {
                    return fallback(old, kind: kind, wait: wait)
                }
                if wait > 0 || reduce {
                    stats.throttled += 1
                    throw limited(max(wait, Int(budget.reset.timeIntervalSince(time))))
                }
            }
            var outbound = request
            outbound.cachePolicy = .reloadIgnoringLocalCacheData
            if let tag = old?.etag {
                outbound.setValue(tag, forHTTPHeaderField: "If-None-Match")
            } else if let date = old?.modified {
                outbound.setValue(date, forHTTPHeaderField: "If-Modified-Since")
            }
            let finalRequest = outbound
            stats.requests += 1
            flight = Flight(
                id: UUID(),
                task: Task {
                    let (data, response) = try await session.data(for: finalRequest)
                    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                    return Wire(data: data, response: http)
                })
            flights[key] = flight
        }
        defer { if flights[key]?.id == flight.id { flights[key] = nil } }
        do {
            let result = try await flight.task.value
            guard !flight.task.isCancelled else { throw CancellationError() }
            let first = flights[key]?.id == flight.id
            let http = result.response
            let code = http.statusCode
            let now = clock()
            func header(_ name: String) -> String? { http.value(forHTTPHeaderField: name) }
            if kind == .api {
                let resource = header("x-ratelimit-resource") ?? bucket
                let secondary =
                    (code == 403 || code == 429) && header("x-ratelimit-remaining") != "0"
                    && (code == 429 || header("retry-after") != nil
                        || String(decoding: result.data.prefix(2048), as: UTF8.self).localizedCaseInsensitiveContains(
                            "rate limit"))
                if first {
                    budgets[resource, default: RateBudget()].observe(http, now: now, secondary: secondary)
                    if secondary {
                        secondaryUntil = max(secondaryUntil, budgets[resource]?.blocked ?? now.addingTimeInterval(60))
                    }
                }
                if code == 429 || (code == 403 && (secondary || header("x-ratelimit-remaining") == "0")) {
                    if first { stats.throttled += 1 }
                    if let old, mode != .manual {
                        return fallback(old, kind: kind, wait: budgets[resource]?.wait(now) ?? 60)
                    }
                    throw limited(budgets[resource]?.wait(now) ?? 60)
                }
            }
            if code == 304, var prior = old {
                if first {
                    prior.date = now
                    store(prior, for: key)
                    stats.unchanged += 1
                }
                return (prior.data, prior.status)
            }
            if let old, mode != .manual, code >= 500 || code == 408 {
                return fallback(old, kind: kind)
            }
            let ok = (200..<300).contains(code) || (allow404 && code == 404)
            if first, isRead, ok {
                let noStore = header("Cache-Control")?.lowercased().contains("no-store") == true
                let raw = request.value(forHTTPHeaderField: "Accept")?.contains("raw") == true
                let valid: Bool
                if kind == .image {
                    valid =
                        result.data.count < 18_000_000
                        && CGImageSourceCreateWithData(result.data as CFData, nil) != nil
                } else if code == 204 || code == 404 || raw {
                    valid = true
                } else {
                    valid = (try? JSONSerialization.jsonObject(with: result.data)) != nil
                }
                if noStore {
                    remove(key)
                } else if valid {
                    store(
                        Entry(
                            data: result.data, status: code, date: now, etag: header("etag"),
                            modified: header("last-modified")), for: key)
                }
            } else if first && isRead && (code == 401 || code == 403 || code == 404) {
                remove(key)
            }
            return (result.data, code)
        } catch let error as URLError where error.code != .cancelled && mode != .manual && old != nil {
            guard let old else { throw error }
            return fallback(old, kind: kind)
        }
    }
}
