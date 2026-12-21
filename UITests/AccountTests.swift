import XCTest

@MainActor
final class AccountTests: XCTestCase {
    func testDefaultWebLoginReturnsToProfile() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-tests", "--web-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
        ]
        app.launch()
        app.buttons["我的"].firstMatch.tap()
        let account = app.buttons["github-account"].firstMatch
        account.tap()
        XCTAssertFalse(app.buttons["获取一次性授权码"].exists)
        app.buttons["web-login"].tap()
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        XCTAssertTrue(account.label.contains("gitbook-ui-test"))
    }
    func testGitHubConsentDoesNotAskForATokenAndCanBeCancelled() {
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-tests", "--oauth-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
        ]
        app.launch()
        app.buttons["我的"].firstMatch.tap()
        app.buttons["github-account"].firstMatch.tap()
        let authorize = app.buttons["request-device-code"]
        XCTAssertTrue(authorize.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["web-login"].exists)
        XCTAssertTrue(app.secureTextFields.allElementsBoundByIndex.isEmpty)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "09-Authorize"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        authorize.tap()
        let code = app.staticTexts["github-user-code"]
        XCTAssertTrue(code.waitForExistence(timeout: 4))
        XCTAssertEqual(code.label, "DEMO-CODE")
        XCTAssertTrue(app.buttons["复制并打开 GitHub"].isHittable)
        let codeScreen = XCTAttachment(screenshot: app.screenshot())
        codeScreen.name = "11-Code"
        codeScreen.lifetime = .keepAlways
        add(codeScreen)
        app.buttons["复制授权码"].tap()
        XCTAssertTrue(app.buttons["已复制"].waitForExistence(timeout: 3))
        XCTAssertTrue(code.exists)
        app.buttons["取消授权"].tap()
        XCTAssertTrue(authorize.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["断开 GitHub 连接"].exists)
    }

    func testUnconfiguredBuildExplainsWhyLoginIsUnavailable() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-tests", "--oauth-unconfigured", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        app.buttons["我的"].firstMatch.tap()
        app.buttons["github-account"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["oauth-unconfigured"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["web-login"].exists)
        XCTAssertFalse(app.buttons["request-device-code"].exists)
    }

    // Only run against an isolated simulator. The native sheet is real, the approval result is simulated.
    func testSystemSheetClosesOnSimulatedApproval() throws {
        #if targetEnvironment(simulator)
            let app = XCUIApplication()
            app.launchArguments = [
                "--ui-tests", "--oauth-fixture", "--oauth-window-test", "-AppleLanguages", "(zh-Hans)",
                "-AppleLocale", "zh_CN",
            ]
            app.launch()
            app.buttons["我的"].firstMatch.tap()
            app.buttons["github-account"].firstMatch.tap()
            app.buttons["request-device-code"].tap()
            let launch = app.buttons["复制并打开 GitHub"]
            XCTAssertTrue(launch.waitForExistence(timeout: 5))
            launch.tap()
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let allowSheet = NSPredicate(format: "label IN %@", ["Continue", "继续"])
            for surface in [app, springboard] {
                let prompt = surface.alerts.firstMatch
                if prompt.waitForExistence(timeout: 6) {
                    let proceed = prompt.buttons.matching(allowSheet).firstMatch
                    if proceed.exists
                        && prompt.staticTexts.allElementsBoundByIndex.contains(where: {
                            $0.label.contains("github.com")
                        })
                    {
                        proceed.tap()
                        break
                    }
                }
            }
            Thread.sleep(forTimeInterval: 3)
            let sheet = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            sheet.name = "SystemWindow"
            sheet.lifetime = .keepAlways
            add(sheet)
            let profile = app.buttons["github-account"]
            XCTAssertTrue(profile.waitForExistence(timeout: 35))
            XCTAssertTrue(profile.isHittable)
            XCTAssertTrue(profile.label.contains("gitbook-ui-test"))
        #else
            throw XCTSkip("只在模拟器验证系统登录窗口")
        #endif
    }
}
