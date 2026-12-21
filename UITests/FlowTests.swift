import XCTest

@MainActor
final class FlowTests: XCTestCase {
    var app: XCUIApplication!
    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-tests", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
    }
    func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
    func tap(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[name].firstMatch
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 4), "Missing \(name)", file: file, line: line)
        button.tap()
    }
    func testCacheSettingsPreserveLibrary() {
        tap("repo-mochidiffusion/mochidiffusion")
        tap("收藏")
        tap("返回")
        tap("我的")
        tap("账号与数据")
        let link = app.buttons["缓存管理"].firstMatch
        if !link.isHittable { app.swipeUp() }
        tap("缓存管理")
        XCTAssertTrue(app.staticTexts["联网请求"].waitForExistence(timeout: 5))
        capture("12-Cache")
        tap("清除缓存")
        tap("确认清除")
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        tap("收藏")
        XCTAssertTrue(app.buttons["repo-mochidiffusion/mochidiffusion"].waitForExistence(timeout: 4))
    }
    func testProject() {
        capture("01-Discover")
        tap("repo-mochidiffusion/mochidiffusion")
        tap("关注作者")
        tap("收藏")
        tap("喜欢")
        capture("02-Detail")
        tap("放大预览")
        tap("关闭预览")
        app.swipeUp()
        capture("03-Actions")
        tap("写私人笔记")
        let body = app.textViews.firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 3))
        body.tap()
        body.typeText("Read the source")
        tap("保存")
        XCTAssertTrue(app.buttons["编辑私人笔记"].waitForExistence(timeout: 3) || app.staticTexts["编辑私人笔记"].exists)
        tap("返回")
        tap("收藏")
        XCTAssertTrue(app.buttons["repo-mochidiffusion/mochidiffusion"].waitForExistence(timeout: 3))
        capture("04-Saved")
        tap("我的")
        capture("05-Profile")
        tap("私密笔记")
        XCTAssertTrue(app.staticTexts["Read the source"].waitForExistence(timeout: 4))
    }
    func testNavigation() {
        tap("热榜")
        tap("3 天")
        XCTAssertTrue(app.buttons["新增 Star 事件"].waitForExistence(timeout: 3))
        capture("06-Trending")
        tap("首页")
        tap("搜索")
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("LocalSend")
        tap("搜索")
        tap("repo-localsend/localsend")
        capture("07-LocalSend")
        tap("浏览源码与动态")
        XCTAssertTrue(app.buttons["源码"].waitForExistence(timeout: 3))
        _ = app.staticTexts[".github"].waitForExistence(timeout: 9)
        capture("08-Source")
    }
    func testHomeMenuOpensEachDestination() {
        let menu = app.buttons["菜单"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        XCTAssertLessThan(menu.frame.minY - app.frame.minY, 110, "首页顶部应紧接状态栏")
        for (item, title) in [
            ("兴趣频道", "兴趣频道"),
            ("我的关注", "关注的作者"),
            ("私密笔记", "私密笔记"),
            ("浏览记录", "浏览记录"),
            ("设置", "设置"),
        ] {
            tap("菜单")
            tap(item)
            let destination = app.navigationBars[title]
            XCTAssertTrue(destination.waitForExistence(timeout: 5), "Missing destination for \(item)")
            destination.buttons.firstMatch.tap()
        }
    }
    func testInterestsAndScroll() {
        tap("管理频道")
        tap("interest-硬件")
        tap("完成")
        let repository = app.buttons["repo-home-assistant/core"]
        XCTAssertTrue(repository.waitForExistence(timeout: 5))
        app.swipeUp()
        let visible = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "repo-"))
            .allElementsBoundByIndex.first { $0.isHittable && $0.frame.minY > 160 && $0.frame.maxY < 745 }
        guard let card = visible else {
            XCTFail("Missing visible project")
            return
        }
        let position = card.frame.minY
        let name = card.identifier
        card.tap()
        tap("返回")
        let restored = app.buttons[name]
        XCTAssertTrue(restored.waitForExistence(timeout: 3))
        XCTAssertEqual(restored.frame.minY, position, accuracy: 15)
    }
    func testImport() {
        tap("添加项目")
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("localsend/localsend")
        tap("收藏并查看")
        XCTAssertTrue(app.buttons["取消收藏"].waitForExistence(timeout: 5))
    }
}
