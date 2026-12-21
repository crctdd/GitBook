import XCTest

@MainActor
final class FollowingUITests: XCTestCase {
    private func following(_ extra: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-tests", extra, "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        app.buttons["关注"].firstMatch.tap()
        return app
    }
    func testGuestGoesToAuthorization() {
        let app = following("--oauth-fixture")
        let signIn = app.buttons["去授权登录"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["去发现"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "10-Following"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        signIn.tap()
        XCTAssertTrue(app.buttons["request-device-code"].waitForExistence(timeout: 4))
    }
    func testSignedInEmptyCanDiscover() {
        let app = following("--empty-following")
        XCTAssertTrue(app.buttons["去发现"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["去授权登录"].exists)
        app.buttons["去发现"].tap()
        XCTAssertTrue(app.buttons["repo-mochidiffusion/mochidiffusion"].waitForExistence(timeout: 4))
    }
    func testFollowingShowsSyncedAuthor() {
        let app = following("--following-fixture")
        XCTAssertTrue(app.buttons["LocalSend"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["去授权登录"].exists)
        app.buttons["LocalSend"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["作者主页"].waitForExistence(timeout: 4))
    }
}
