import XCTest

@testable import GitBook

private final class CacheTransport: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        Thread.sleep(forTimeInterval: 0.045)
        var status = 200
        var data = Data(#"{"ok":true}"#.utf8)
        var headers = ["ETag": "\"hello\"", "Content-Type": "application/json"]
        if request.value(forHTTPHeaderField: "If-None-Match") == "\"hello\"" {
            status = 304
            data = Data()
        }
        if url.path == "/limited" {
            status = 403
            headers["x-ratelimit-remaining"] = "0"
            headers["x-ratelimit-reset"] = String(Int(Date().timeIntervalSince1970) + 60)
        }
        if url.path == "/slow" {
            status = 429
            headers["Retry-After"] = "65"
        }
        if url.path == "/forbidden" { status = 403 }
        if url.path == "/transient" && status == 304 {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        if url.path == "/nostore" { headers["Cache-Control"] = "no-store" }
        let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class ResponseCacheTests: XCTestCase {
    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.protocolClasses = [CacheTransport.self]
        return URLSession(configuration: config)
    }
    private func request(_ path: String) -> URLRequest {
        URLRequest(url: URL(string: "https://api.github.com/" + path)!)
    }
    func testDeduplicatesRevalidatesAndKeepsAccountsAndPagesSeparate() async throws {
        let client = session()
        let cache = ResponseCache()
        let req = request("items?page=1")
        async let first = cache.load(req, session: client, scope: "a", ttl: 60)
        async let second = cache.load(req, session: client, scope: "a", ttl: 60)
        let results = try await [first, second]
        XCTAssertEqual(results[0].0, results[1].0)
        let hit = try await cache.load(req, session: client, scope: "a", ttl: 60)
        let validated = try await cache.load(req, session: client, scope: "a", ttl: 60, mode: .manual)
        XCTAssertEqual(validated.0, hit.0)
        _ = try await cache.load(req, session: client, scope: "b", ttl: 60)
        _ = try await cache.load(request("items?page=2"), session: client, scope: "a", ttl: 60)
        let stats = await cache.report()
        XCTAssertEqual(stats.requests, 4)
        XCTAssertEqual(stats.merged, 1)
        XCTAssertEqual(stats.unchanged, 1)
        XCTAssertEqual(stats.hits, 1)
    }
    func testDiskPersistenceLimitAndClear() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = session()
        let cache = ResponseCache(folder: folder, capacity: 900)
        let req = request("items")
        _ = try await cache.load(req, session: client, scope: "a", ttl: 60)
        let second = ResponseCache(folder: folder, capacity: 900)
        _ = try await second.load(req, session: client, scope: "a", ttl: 60)
        var stats = await second.report()
        XCTAssertEqual(stats.hits, 1)
        for i in 0...9 { _ = try await second.load(request("items\(i)"), session: client, scope: "b", ttl: 60) }
        stats = await second.report()
        XCTAssertGreaterThan(stats.bytes, 0)
        XCTAssertLessThanOrEqual(stats.bytes, 900)
        await second.clear()
        stats = await second.report()
        XCTAssertEqual(stats.bytes, 0)
        do {
            _ = try await second.load(req, session: client, scope: "a", ttl: 60, mode: .cached)
            XCTFail("cleared data reused")
        } catch {}
    }
    func testNeverCacheWritesOrNoStore() async throws {
        let client = session()
        let cache = ResponseCache()
        var req = request("items")
        req.httpMethod = "POST"
        for _ in 0...1 {
            _ = try await cache.load(req, session: client, scope: "a", ttl: 60)
            _ = try await cache.load(request("nostore"), session: client, scope: "a", ttl: 60)
        }
        let stats = await cache.report()
        XCTAssertEqual(stats.requests, 4)
    }
    func testExpiredDataOnOfflineRequest() async throws {
        let client = session()
        let cache = ResponseCache()
        let req = request("transient")
        let first = try await cache.load(req, session: client, scope: "a", ttl: 0.00001)
        try await Task.sleep(nanoseconds: 4_000_000)
        let second = try await cache.load(req, session: client, scope: "a", ttl: 0.00001)
        XCTAssertEqual(first.0, second.0)
        let stats = await cache.report()
        XCTAssertEqual(stats.stale, 1)
    }
    func testLimitsKeepReadsButDontRetryOrMaskForbidden() async throws {
        let client = session()
        let cache = ResponseCache()
        let deny = try await cache.load(request("forbidden"), session: client, scope: "a", ttl: 60)
        XCTAssertEqual(deny.1, 403)
        _ = try await cache.load(request("items"), session: client, scope: "a", ttl: 60)
        for endpoint in ["limited", "other"] {
            do {
                _ = try await cache.load(request(endpoint), session: client, scope: "a", ttl: 60)
                XCTFail("budget missing")
            } catch { XCTAssertTrue(error is ServiceError) }
        }
        _ = try await cache.load(request("items"), session: client, scope: "a", ttl: 60)
        _ = try await cache.load(request("search/repositories"), session: client, scope: "a", ttl: 60)
        let stats = await cache.report()
        XCTAssertEqual(stats.requests, 4)
        XCTAssertEqual(stats.hits, 1)
        XCTAssertEqual(stats.core, 0)
        let secondary = ResponseCache()
        for path in ["slow", "search/repositories"] {
            do {
                _ = try await secondary.load(request(path), session: client, scope: "a", ttl: 60)
                XCTFail("Retry-After ignored")
            } catch { XCTAssertTrue(error is ServiceError) }
        }
        let limits = await secondary.report()
        XCTAssertEqual(limits.requests, 1)
    }
    @MainActor func testAutoUpdateProtectsOldScrollAndCursor() async {
        var index = 0
        let current = Results(clock: { Date(timeIntervalSince1970: Double(index * 1000)) }) { _, _, page in
            (0..<24).map { Project(full_name: "owner/\(page*24+$0+index)") }
        }
        await current.start("latest")
        await current.next()
        let old = current.items
        current.offset = 870
        index = 10
        await current.start("latest", keepPosition: true)
        XCTAssertEqual(current.items, old)
        XCTAssertEqual(current.offset, 870)
        XCTAssertNotNil(current.pending)
        current.applyPending()
        XCTAssertEqual(current.items.count, 24)
        XCTAssertEqual(current.items.first?.full_name, "owner/34")
        XCTAssertEqual(current.offset, 0)
    }
}
