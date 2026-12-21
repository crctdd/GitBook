import XCTest

@MainActor
final class PaginationTests: XCTestCase {
    func testPullToRefreshUpdatesTheLatestFeed() {
        verifyPullToRefresh(using: "--test-scroll-refresh-control")
    }

    func testCurrentOSRefreshUpdatesTheLatestFeed() {
        verifyPullToRefresh()
    }

    func testOverscrollRefreshUpdatesTheLatestFeed() {
        verifyPullToRefresh(using: "--test-scroll-overscroll-refresh")
    }

    private func verifyPullToRefresh(using implementation: String? = nil) {
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-tests", "--pagination-fixture",
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
        ]
        if let implementation { app.launchArguments.append(implementation) }
        app.launch()
        app.buttons["最新"].firstMatch.tap()
        let first = app.buttons["repo-sample/repo-1"]
        let updated = app.buttons["repo-sample/refreshed"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        XCTAssertFalse(updated.exists)

        pullToRefresh(in: app)

        XCTAssertTrue(updated.waitForExistence(timeout: 8))
        XCTAssertFalse(first.exists)
    }

    func testCurrentOSRefreshUpdatesCollectionsAndEmptyStarList() {
        verifyCollectionsRefresh()
    }

    func testOverscrollRefreshUpdatesCollectionsAndEmptyStarList() {
        verifyCollectionsRefresh(using: "--test-scroll-overscroll-refresh")
    }

    func testLegacyRefreshUpdatesCollectionsAndEmptyStarList() {
        verifyCollectionsRefresh(using: "--test-scroll-refresh-control")
    }

    func testSavedRefreshButtonUpdatesCollection() {
        let app = openCollections()
        let saved = app.buttons["repo-fixture/saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertEqual(saved.label, "收藏初始资料")
        app.buttons["刷新收藏夹"].tap()
        expectLabel("收藏资料已更新", on: saved)
    }

    private func openCollections(using implementation: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-tests", "--saved-refresh-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
        ]
        if let implementation { app.launchArguments.append(implementation) }
        app.launch()
        app.buttons["收藏"].firstMatch.tap()
        return app
    }

    private func verifyCollectionsRefresh(using implementation: String? = nil) {
        let app = openCollections(using: implementation)
        let systemVersion = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        let shortPull = implementation == "--test-scroll-overscroll-refresh"
            || (implementation == nil && (16...17).contains(systemVersion))
        let saved = app.buttons["repo-fixture/saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertEqual(saved.label, "收藏初始资料")
        pullToRefresh(in: app, shortPull: shortPull)
        expectLabel("收藏资料已更新", on: saved)

        app.buttons["喜欢"].firstMatch.tap()
        let liked = app.buttons["repo-fixture/liked"]
        XCTAssertTrue(liked.waitForExistence(timeout: 5))
        XCTAssertEqual(liked.label, "喜欢初始资料")
        pullToRefresh(in: app, shortPull: shortPull)
        expectLabel("喜欢资料已更新", on: liked)

        app.buttons["GitHub Star"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["还没有GitHub Star的项目"].waitForExistence(timeout: 5))
        pullToRefresh(in: app, shortPull: shortPull)
        XCTAssertTrue(app.buttons["repo-fixture/refreshed-star"].waitForExistence(timeout: 8))
    }

    private func expectLabel(_ label: String, on element: XCUIElement) {
        expectation(for: NSPredicate(format: "label == %@", label), evaluatedWith: element)
        waitForExpectations(timeout: 8)
    }

    private func pullToRefresh(
        in app: XCUIApplication, shortPull: Bool = false,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard let feed = app.scrollViews.allElementsBoundByIndex.first(where: {
            $0.isHittable && $0.frame.height > app.frame.height / 2
        }) else {
            return XCTFail("找不到可以下拉的列表", file: file, line: line)
        }
        let start = feed.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        let end = shortPull
            ? start.withOffset(CGVector(dx: 0, dy: 96))
            : feed.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        start.press(forDuration: 0.1, thenDragTo: end)
    }

    func testLatestScroll() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-tests", "--pagination-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
        ]
        app.launch()
        app.buttons["最新"].firstMatch.tap()
        XCTAssertTrue(app.buttons["repo-sample/repo-1"].waitForExistence(timeout: 5))
        let spinner = app.activityIndicators["pager-loading"].firstMatch
        for index in [24, 48, 72] {
            let card = app.buttons["repo-sample/repo-\(index)"].firstMatch
            for _ in 0..<6 {
                app.swipeUp(velocity: .fast)
                if spinner.exists { break }
            }
            guard spinner.exists else {
                XCTFail("没有触发第 \(index) 条后的自动加载")
                return
            }
            XCTAssertTrue(card.isHittable)
            let y = card.frame.minY
            XCTAssertTrue(spinner.waitForNonExistence(timeout: 6))
            XCTAssertTrue(card.isHittable)
            if index == 48 {
                let retry = app.buttons["重试"].firstMatch
                XCTAssertTrue(retry.waitForExistence(timeout: 3))
                retry.tap()
                XCTAssertTrue(spinner.waitForExistence(timeout: 2))
                XCTAssertTrue(card.isHittable)
                XCTAssertTrue(spinner.waitForNonExistence(timeout: 6))
                XCTAssertFalse(retry.exists)
            }
            XCTAssertTrue(card.isHittable)
            XCTAssertEqual(card.frame.minY, y, accuracy: 12, "追加后原卡片的位置发生跳动")
            if index == 72 {
                app.buttons["发现"].firstMatch.tap()
                XCTAssertTrue(app.buttons["repo-mochidiffusion/mochidiffusion"].waitForExistence(timeout: 4))
                app.buttons["最新"].firstMatch.tap()
                XCTAssertTrue(card.waitForExistence(timeout: 4))
                XCTAssertTrue(card.isHittable, "切换后未回到列表底部")
                XCTAssertEqual(card.frame.minY, y, accuracy: 24)
            }
        }
        XCTAssertTrue(app.staticTexts["已经到底了"].waitForExistence(timeout: 3))
    }
}
