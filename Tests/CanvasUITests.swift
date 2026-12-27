import XCTest

/// Run the Debug configuration on an iPad. Each launch opens an isolated test
/// workspace. This suite uses local drawing and capture only, never Send.
@MainActor
final class CanvasUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-canvasUITesting", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        XCTAssertTrue(app.buttons["toggleBoard"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.webViews["boardWeb"].exists, "普通对话应以单栏打开")
        return app
    }

    private func tap(_ element: XCUIElement, timeout: TimeInterval = 8,
                     file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "控件未出现", file: file, line: line)
        XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: timeout),
                      "控件不可操作", file: file, line: line)
        element.tap()
    }

    private func snapshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testChatHistoryAndSettings() {
        let app = launch()
        snapshot(app, "01 普通对话")
        tap(app.buttons["newChat"])
        tap(app.buttons["history"])
        let historyClose = app.buttons["historyClose"]
        XCTAssertTrue(historyClose.waitForExistence(timeout: 5))
        snapshot(app, "02 历史记录")
        tap(historyClose)
        XCTAssertTrue(historyClose.waitForNonExistence(timeout: 5))

        tap(app.buttons["settings"])
        let settingsClose = app.buttons["settingsClose"]
        XCTAssertTrue(settingsClose.waitForExistence(timeout: 5))
        snapshot(app, "03 设置")
        tap(settingsClose)
        XCTAssertTrue(settingsClose.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["newChat"].waitForExistence(timeout: 5))
    }

    // No microphone permissions, real pairing data or model calls in UI tests.
    func testVoiceAndPairingEntryPoints() {
        let app = launch()
        XCTAssertTrue(app.buttons["dictate"].isHittable)
        tap(app.buttons["voiceChat"])
        let end = app.buttons["endVoice"]
        XCTAssertTrue(end.waitForExistence(timeout:8))
        snapshot(app,"14 语音聊天")
        tap(end)
        XCTAssertTrue(end.waitForNonExistence(timeout:6))
        tap(app.buttons["settings"])
        XCTAssertTrue(app.buttons["scanWorkstation"].waitForExistence(timeout:8))
        snapshot(app,"15 工作站与账号")
        tap(app.buttons["settingsClose"])
        XCTAssertTrue(app.buttons["settingsClose"].waitForNonExistence(timeout:5))
        XCTAssertTrue(app.buttons["dictate"].isHittable)
    }

    func testBoardDrawingFocusAndCapture() {
        let app = launch()
        let attachment = app.descendants(matching: .any).matching(identifier: "composerAttachment").firstMatch
        XCTAssertFalse(attachment.exists)
        tap(app.buttons["toggleBoard"])
        let web = app.webViews["boardWeb"].firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 25), "画布未完成加载")
        let pen = web.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "画笔", "Draw")
        ).firstMatch
        XCTAssertTrue(pen.waitForExistence(timeout: 12), "未找到 tldraw 绘图工具")
        XCTAssertTrue(app.buttons["boardInsertPhoto"].exists)
        snapshot(app, "04 对话与白板")

        let splitWidth = web.frame.width
        tap(app.buttons["boardFocus"])
        XCTAssertTrue(app.buttons["boardFocus"].waitForExistence(timeout: 5))
        XCTAssertGreaterThan(web.frame.width, splitWidth, "专注模式应扩展画布")
        tap(pen)
        let start = web.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.38))
        // A long, almost horizontal stroke belongs to the editor. The same
        // movement in the header closes the board in NavigationUITests.
        let end = web.coordinate(withNormalizedOffset: CGVector(dx: 0.73, dy: 0.43))
        start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.05)
        XCTAssertTrue(app.buttons["boardFocus"].isHittable, "向右画线不能收起画布")
        XCTAssertFalse(app.buttons["historyClose"].exists, "向右画线不能展开历史")
        snapshot(app, "05 全屏手绘")
        tap(app.buttons["boardFocus"])
        XCTAssertTrue(app.buttons["toggleBoard"].waitForExistence(timeout: 5))
        XCTAssertEqual(web.frame.width, splitWidth, accuracy: 3)

        // Empty canvases reject capture. A new attachment confirms both the
        // drag produced actual drawing content and the native bridge received it.
        tap(app.buttons["boardAsk"])
        XCTAssertTrue(attachment.waitForExistence(timeout: 12), "手绘内容未作为图片加入输入框")
        snapshot(app, "06 画布引用")
        tap(app.buttons["toggleBoard"])
        XCTAssertTrue(web.waitForNonExistence(timeout: 6))
        XCTAssertTrue(attachment.exists, "收起画布后应保留待发送的引用")
        tap(attachment)
        XCTAssertTrue(attachment.waitForNonExistence(timeout: 4))
        tap(app.buttons["toggleBoard"])
        XCTAssertTrue(web.waitForExistence(timeout: 5))
        tap(app.buttons["boardAsk"])
        XCTAssertTrue(attachment.waitForExistence(timeout: 12), "重新展开画布后应可再次引用原笔迹")
    }

    func testPencilKitPresentationAndCancel() {
        let app = launch()
        tap(app.buttons["beginSketch"])
        let save = app.buttons["保存批注"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["绘图设置"].exists)
        snapshot(app, "07 原生手写")
        tap(app.buttons["取消"])
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["beginSketch"].waitForExistence(timeout: 5))
    }

    func testPencilKitStrokeToBoard() {
        let app = launch()
        tap(app.buttons["beginSketch"])
        tap(app.buttons["绘图设置"])
        tap(app.buttons["也可用手指绘制"])
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.43))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.61, dy: 0.57))
        start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.05)
        let undo = app.navigationBars["手写"].buttons["撤销"]
        let redo = app.navigationBars["手写"].buttons["重做"]
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        tap(undo)
        XCTAssertTrue(redo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        tap(redo)
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        snapshot(app, "08 PencilKit 笔迹")
        tap(app.buttons["保存批注"])
        let ask = app.buttons["boardAsk"]
        XCTAssertTrue(ask.waitForExistence(timeout: 14))
        XCTAssertTrue(ask.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        tap(ask)
        XCTAssertTrue(app.buttons["composerAttachment"].waitForExistence(timeout: 15))
        snapshot(app, "09 手写页引用")
    }
}
