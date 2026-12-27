import XCTest

@MainActor final class DeviceUITests:XCTestCase {
    // Run alongside Scripts/DeviceUITests/fixture.mjs. Only the simulator
    // debug build accepts the isolated, short-lived loopback fixture.
    private func tap(_ item: XCUIElement, file:StaticString = #filePath, line:UInt = #line) {
        XCTAssertTrue(item.waitForExistence(timeout:10), "目标未出现",file:file,line:line)
        XCTAssertTrue(item.wait(for:\.isHittable,toEqual:true,timeout:5),"目标不可点击",file:file,line:line)
        item.tap()
    }
    private func capture(_ app:XCUIApplication,_ name:String) {
        let image = XCTAttachment(screenshot:app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
    private func computers() async throws -> Data {
        continueAfterFailure = false
        let url = URL(string:"http://127.0.0.1:18780/fixtures")!
        var request = URLRequest(url:url)
        request.timeoutInterval = 2
        guard let (fixture,response) = try? await URLSession.shared.data(for:request),
              (response as? HTTPURLResponse)?.statusCode == 200, fixture.count < 4096 else {
            throw XCTSkip("请先运行 node Scripts/DeviceUITests/fixture.mjs")
        }
        return fixture
    }
    private func launch(_ fixture:Data) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-canvasUITesting","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["ZH_TEST_COMPUTERS"] = String(decoding:fixture,as:UTF8.self)
        app.launch()
        return app
    }
    func testRePairAndOpenProject() async throws {
        #if targetEnvironment(simulator)
        let fixture = try await computers()
        var devices = try XCTUnwrap(JSONSerialization.jsonObject(with:fixture) as? [[String:String]])
        let old = try XCTUnwrap(devices.first)
        let url = try XCTUnwrap(old["url"])
        XCTAssertEqual(url,"wss://127.0.0.1:18781")
        devices[0]["pin"] = String(repeating:"0",count:64)
        let app = launch(try JSONSerialization.data(withJSONObject:devices))
        tap(app.buttons["openCodex"])
        tap(app.buttons["addComputer"])
        tap(app.descendants(matching:.any).matching(identifier:"手动输入连接信息").firstMatch)
        let address = app.textFields["电脑地址"]
        tap(address)
        address.typeText(url)
        let token = app.secureTextFields.firstMatch
        tap(token)
        token.typeText(try XCTUnwrap(old["token"]))
        let pin = app.descendants(matching:.any).matching(identifier:"证书 SHA-256 指纹").firstMatch
        tap(pin)
        pin.typeText(try XCTUnwrap(old["pin"]))
        tap(app.buttons["verifyHost"])
        tap(app.buttons["已核对是原电脑，保留任务和画布关联"])
        let project = app.descendants(matching:.any).matching(identifier:"project-设计白板").firstMatch
        XCTAssertTrue(project.waitForExistence(timeout:12))
        tap(project)
        tap(app.buttons["newRemoteTask"])
        XCTAssertTrue(app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS %@", "127.0.0.1 · 设计白板")).firstMatch.waitForExistence(timeout:8))
        #endif
    }
    func testTwoComputersAndOverlappingIdentifiers() async throws {
        #if targetEnvironment(simulator)
        let app = launch(try await computers())
        func item(_ id:String) -> XCUIElement {
            app.descendants(matching:.any).matching(identifier:id).firstMatch
        }
        func task(_ name:String) -> XCUIElement {
            app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS %@",name)).firstMatch
        }
        tap(app.buttons["openCodex"])
        let mac = item("computer-Mac Studio"), pc = item("computer-Windows PC")
        XCTAssertTrue(mac.waitForExistence(timeout:8))
        XCTAssertTrue(pc.waitForExistence(timeout:8))
        XCTAssertTrue(task("2 个项目").waitForExistence(timeout:12))
        capture(app,"16 多台电脑")
        tap(mac)
        XCTAssertTrue(item("project-产品手册").waitForExistence(timeout:10))
        XCTAssertFalse(item("project-游戏原型").exists)
        capture(app,"17 电脑项目列表")
        tap(item("project-设计白板"))
        let id = "thread-01a2b705-1d68-79d3-b3db-32dfdc174740"
        XCTAssertTrue(item(id).waitForExistence(timeout:8))
        XCTAssertTrue(item(id).label.contains("设计白板测试任务"))
        capture(app,"18 项目会话")
        tap(item(id))
        XCTAssertTrue(task("设计白板历史内容").waitForExistence(timeout:8))
        tap(app.buttons["toggleBoard"])
        XCTAssertTrue(app.webViews["boardWeb"].waitForExistence(timeout:12))
        tap(app.buttons["history"])
        tap(app.buttons["deviceDirectory"])
        tap(pc)
        XCTAssertTrue(item("project-地图编辑器").waitForExistence(timeout:10))
        XCTAssertFalse(item("project-设计白板").exists)
        tap(item("project-游戏原型"))
        XCTAssertTrue(item(id).waitForExistence(timeout:8))
        XCTAssertTrue(item(id).label.contains("游戏原型测试任务"))
        tap(item(id))
        XCTAssertTrue(task("游戏原型历史内容").waitForExistence(timeout:8))
        XCTAssertFalse(task("设计白板历史内容").exists)
        XCTAssertFalse(app.webViews["boardWeb"].exists)
        capture(app,"19 切换电脑后")
        tap(app.buttons["history"])
        tap(task("设计白板测试任务"))
        XCTAssertTrue(task("设计白板历史内容").waitForExistence(timeout:8))
        XCTAssertFalse(task("游戏原型历史内容").exists)
        XCTAssertTrue(task("Mac Studio · 设计白板").waitForExistence(timeout:5))
        XCTAssertTrue(app.webViews["boardWeb"].waitForExistence(timeout:10))
        #endif
    }
}
