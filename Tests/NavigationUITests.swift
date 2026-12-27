import XCTest

@MainActor
final class NavigationUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-canvasUITesting", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        XCTAssertTrue(app.buttons["toggleBoard"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["historyClose"].exists)
        XCTAssertFalse(app.webViews["boardWeb"].exists)
        return app
    }

    private func drag(_ app: XCUIApplication, from start: CGVector, to end: CGVector) {
        let origin = app.coordinate(withNormalizedOffset: start)
        let destination = app.coordinate(withNormalizedOffset: end)
        origin.press(forDuration: 0.06, thenDragTo: destination, withVelocity: .default, thenHoldForDuration: 0.05)
    }

    private func swipe(_ app: XCUIApplication, from x: CGFloat, to end: CGFloat, y: CGFloat = 0.23) {
        drag(app, from: CGVector(dx: x, dy: y), to: CGVector(dx: end, dy: y))
    }

    private func snapshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testHistoryDrawerAndBoardSwipes() {
        let app = launch()
        let frame = app.frame
        let close = app.buttons["historyClose"]
        let web = app.webViews["boardWeb"].firstMatch

        // Start well inside the empty chat, away from screen edges and quick actions.
        swipe(app, from: 0.22, to: 0.70)
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let bar = app.navigationBars.firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let panel = bar.frame
        snapshot(app, "10 右滑展开历史")
        XCTAssertEqual(panel.minX, frame.minX, accuracy: 24, "历史栏应紧贴窗口左侧")
        XCTAssertGreaterThan(panel.width, 220)
        XCTAssertLessThan(panel.width, min(420, frame.width * 0.94), "历史栏应只占左侧一列")
        XCTAssertFalse(web.exists)

        // Swipe inside the empty lower part of the drawer, below the conversation rows.
        let start = (panel.maxX - frame.minX - 40) / frame.width
        drag(app, from: CGVector(dx: start, dy: 0.80), to: CGVector(dx: 44 / frame.width, dy: 0.80))
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["history"].waitForExistence(timeout: 5))
        XCTAssertFalse(web.exists, "收起历史不应同时展开画布")

        swipe(app, from: 0.72, to: 0.24)
        XCTAssertTrue(web.waitForExistence(timeout: 20))
        let ask = app.buttons["boardAsk"]
        XCTAssertTrue(ask.waitForExistence(timeout: 5))
        XCTAssertTrue(ask.wait(for: \.isEnabled, toEqual: true, timeout: 20))
        XCTAssertFalse(close.exists)
        if frame.width >= 710 {
            XCTAssertGreaterThan(web.frame.minX, frame.minX + 240, "宽窗口应保留左侧对话")
            XCTAssertTrue(app.buttons["history"].exists)
        }
        snapshot(app, "11 左滑展开画布")

        if frame.width >= 710 {
            swipe(app, from: 0.14, to: 0.72)
            XCTAssertTrue(web.waitForNonExistence(timeout: 5), "分屏时从聊天区右滑应先收起画布")
            XCTAssertFalse(close.exists, "收起画布不应同时展开历史")
            swipe(app, from: 0.14, to: 0.72)
            XCTAssertTrue(close.waitForExistence(timeout: 5), "再次右滑应展开历史")
            swipe(app, from: 0.82, to: 0.22)
            XCTAssertTrue(close.waitForNonExistence(timeout: 5), "从遮罩左滑应收起历史")
            XCTAssertTrue(app.buttons["toggleBoard"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["boardAsk"].exists, "收起历史的手势不能穿透遮罩打开画布")
        }
    }

    func testSwipeStartRegionsAndFullscreenBoard() {
        let app = launch()
        let close = app.buttons["historyClose"]
        let ask = app.buttons["boardAsk"]
        swipe(app, from: 0.37, to: 0.06)
        XCTAssertFalse(ask.exists, "从聊天左半区左滑不应打开画布")
        swipe(app, from: 0.63, to: 0.94)
        XCTAssertFalse(close.exists, "从聊天右半区右滑不应打开历史")

        swipe(app, from: 0.76, to: 0.28)
        XCTAssertTrue(ask.waitForExistence(timeout: 5))
        XCTAssertTrue(ask.wait(for: \.isEnabled, toEqual: true, timeout: 20))
        let frame = app.frame
        if frame.width >= 710 {
            app.buttons["boardFocus"].tap()
        }
        // The chat stays mounted at zero width to preserve its draft and scroll position.
        let web = app.webViews["boardWeb"].firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 5))
        XCTAssertEqual(web.frame.width, frame.width, accuracy: 4, "画布应占满屏幕宽度")
        let title = app.staticTexts["boardTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        // SwiftUI may expose the whole draggable header as one static text.
        // Start near its leading edge, clear of the back button and toolbar.
        let x = (title.frame.minX - frame.minX + 42) / frame.width
        let y = (title.frame.midY - frame.minY) / frame.height
        swipe(app, from: x, to: 0.80, y: y)
        XCTAssertTrue(ask.waitForNonExistence(timeout: 5), "从全屏画布标题栏右滑应收起画布")
        XCTAssertTrue(app.buttons["toggleBoard"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(close.exists)
    }

    func testSwipeDownDismissesKeyboardAndKeepsDraft() throws {
        let app = launch()
        let composer = app.descendants(matching: .any).matching(identifier: "composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap()
        let keyboard = app.keyboards.firstMatch
        guard keyboard.waitForExistence(timeout: 5) else {
            snapshot(app, "12 当前环境未显示软件键盘")
            throw XCTSkip("未显示软件键盘，无法验证收起动画。")
        }

        let draft = "20261227"
        composer.typeText(draft)
        XCTAssertEqual(composer.value as? String, draft)
        XCTAssertTrue(keyboard.exists)
        snapshot(app, "12 输入草稿")

        // Use the visible space between the header and composer in either orientation.
        let frame = app.frame
        let top = app.buttons["history"].frame.maxY - frame.minY + 24
        let bottom = min(top + 140, composer.frame.minY - frame.minY - 28)
        XCTAssertGreaterThan(bottom - top, 40)
        drag(app, from: CGVector(dx: 0.12, dy: top / frame.height),
             to: CGVector(dx: 0.12, dy: bottom / frame.height))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), "在聊天空白区域下滑应收起键盘")
        XCTAssertEqual(composer.value as? String, draft, "收起键盘应保留未发送的草稿")
        XCTAssertFalse(app.buttons["historyClose"].exists)
        XCTAssertFalse(app.webViews["boardWeb"].exists)
        snapshot(app, "13 收键盘后保留草稿")
    }
}
