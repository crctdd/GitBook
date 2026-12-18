import XCTest

@MainActor
final class PaginationTests: XCTestCase {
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
