import XCTest

// Real screens only, using isolated local data. Opt in on a dedicated store simulator.
extension FlowTests {
    func testStoreScreens() throws {
        guard ProcessInfo.processInfo.environment["GITBOOK_SCREENSHOTS"] == "1" else {
            throw XCTSkip("仅在商店专用模拟器上采集")
        }
        func shot(_ name:String,delay:Double=1.1) {
            Thread.sleep(forTimeInterval:delay)
            let picture = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
            picture.name = "store-" + name
            picture.lifetime = .keepAlways
            add(picture)
        }
        shot("01-Explore")
        for id in ["excalidraw/excalidraw","mochidiffusion/mochidiffusion","codeeditapp/codeedit","localsend/localsend"] {
            tap("repo-" + id)
            tap("收藏")
            if id == "mochidiffusion/mochidiffusion" {
                tap("喜欢")
                shot("02-Story", delay:2)
            }
            if id == "localsend/localsend" { shot("03-Send",delay:1.8) }
            tap("返回")
        }
        tap("收藏")
        shot("04-Collection")
        tap("热榜")
        shot("05-Top",delay:4)
        tap("3 天")
        shot("06-Trending",delay:7)
        tap("首页")
        tap("AI")
        shot("07-AI",delay:2)
        tap("推荐")
        tap("repo-localsend/localsend")
        tap("浏览源码与动态")
        _ = app.staticTexts[".github"].waitForExistence(timeout:12)
        shot("08-Code")
        tap("动态")
        shot("09-Commits",delay:4)
        tap("README")
        shot("10-Readme",delay:4)
    }
}
