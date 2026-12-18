import XCTest

@testable import GitBook

@MainActor
final class PagingModelTests: XCTestCase {
    private func batch(_ start: Int, count: Int = 24) -> [Project] {
        (start..<(start + count)).map { Project(full_name: "author/item-\($0)") }
    }

    func testAppendKeepsThePrefixWhileLoadingAndDeduplicatesOverlaps() async {
        let first = batch(1)
        let second = batch(21)
        var pages: [Int] = []
        var pending: CheckedContinuation<[Project], Never>?
        let results = Results { _, _, page in
            pages.append(page)
            if page == 1 { return first }
            return await withCheckedContinuation { pending = $0 }
        }
        await results.start("latest")
        let load = Task { await results.next() }
        await Task.yield()
        while pending == nil { await Task.yield() }
        XCTAssertTrue(results.loading)
        XCTAssertEqual(results.items, first)
        await results.next()
        XCTAssertEqual(pages, [1, 2])
        pending?.resume(returning: second)
        await load.value
        XCTAssertEqual(results.items, batch(1, count: 44))
        XCTAssertFalse(results.loading)
    }

    func testErrorRetriesSamePageAndEmptyPageKeepsAllItems() async {
        var pages: [Int] = []
        let first = batch(1)
        let second = batch(25)
        let results = Results { _, _, page in
            pages.append(page)
            if pages.count == 2 { throw URLError(.timedOut) }
            return page == 1 ? first : page == 2 ? second : []
        }
        await results.start("latest")
        await results.next()
        XCTAssertEqual(results.items, first)
        XCTAssertNotNil(results.error)
        await results.next()
        XCTAssertNil(results.error)
        XCTAssertEqual(results.items, first + second)
        await results.next()
        await results.next()
        XCTAssertFalse(results.more)
        XCTAssertEqual(results.items, first + second)
        XCTAssertEqual(pages, [1, 2, 2, 3])
    }

    func testRefreshKeepsPagesOnFailureAndEmptyResponse() async {
        let initial = batch(1, count: 48)
        let replacement = batch(80)
        var pages: [Int] = []
        let results = Results { _, _, page in
            pages.append(page)
            switch pages.count {
            case 1, 2: return Array(initial.dropFirst((page - 1) * 24).prefix(24))
            case 3: throw URLError(.cannotLoadFromNetwork)
            case 4: return []
            default: return replacement
            }
        }
        await results.start("latest")
        await results.next()
        await results.start("latest")
        XCTAssertNotNil(results.error)
        XCTAssertEqual(results.items, initial)
        await results.next()
        XCTAssertEqual(results.items, initial)
        await results.start("latest")
        XCTAssertEqual(results.items, replacement)
        XCTAssertEqual(pages, [1, 2, 1, 1, 1])
    }

    func testChannelSwitchIgnoresDelayedPreviousPage() async {
        var pending: CheckedContinuation<[Project], Never>?
        let old = batch(1)
        let new = batch(51)
        let results = Results { query, _, page in
            if query == "other" { return new }
            if page == 1 { return old }
            return await withCheckedContinuation { pending = $0 }
        }
        await results.start("latest")
        let append = Task { await results.next() }
        while pending == nil { await Task.yield() }
        await results.start("other")
        pending?.resume(returning: old)
        await append.value
        XCTAssertEqual(results.items, new)
        XCTAssertFalse(results.loading)
    }
}
