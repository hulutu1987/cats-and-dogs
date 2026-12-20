import XCTest

extension MobileFlowTests {
    @MainActor func testFirebaseTextCommunity() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["CATS_SPARK_QA"] == "1", "在单独的 Firebase 测试安装中使用临时账号验证。")
        let email = try XCTUnwrap(env["CATS_SPARK_EMAIL"])
        let password = try XCTUnwrap(env["CATS_SPARK_PASSWORD"])
        let label = try XCTUnwrap(env["CATS_SPARK_POST"])
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.example.catsdogs.staging")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        func shot(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        }
        func dismissSavePassword() {
            // Some simulator runtimes present the sheet again after the first tap.
            let sheet = app.sheets["保存密码？"]
            guard sheet.waitForExistence(timeout: 3) else { return }
            for _ in 0..<3 {
                let later = sheet.buttons["以后"]
                guard later.waitForExistence(timeout: 1) else { break }
                later.tap()
                if sheet.waitForNonExistence(timeout: 2) { break }
            }
            XCTAssertFalse(sheet.exists)
        }
        if let peerReply = env["CATS_SPARK_VERIFY_REPLY"], let postID = env["CATS_SPARK_VERIFY_POST"] {
            let field = app.textFields["spark-email"]
            XCTAssertTrue(field.waitForExistence(timeout: 15)); field.tap(); field.typeText(email)
            let secure = app.secureTextFields["spark-password"]; secure.tap(); secure.typeText(password)
            app.buttons["spark-auth-submit"].tap()
            let row = app.buttons["spark-post-" + postID]
            XCTAssertTrue(row.waitForExistence(timeout: 40))
            dismissSavePassword()
            row.tap()
            XCTAssertTrue(app.staticTexts[peerReply].waitForExistence(timeout: 30))
            shot("firebase-ios-read-android")
            app.navigationBars.buttons.firstMatch.tap()
            app.buttons["spark-profile"].tap(); app.buttons["spark-signout"].tap()
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            return
        }
        func enterCredentials(register: Bool) {
            if register { app.buttons["注册"].tap() }
            let field = app.textFields["spark-email"]
            field.tap(); field.typeText(email)
            let secure = app.secureTextFields["spark-password"]
            secure.tap()
            if register {
                let generated = app.buttons["GenerateStrongPasswordButton"]
                if generated.waitForExistence(timeout: 2) { app.buttons["xmark"].tap() }
            }
            secure.typeText(password)
            if register && app.buttons["GenerateStrongPasswordButton"].exists {
                app.buttons["xmark"].tap()
                secure.tap()
                let count = (secure.value as? String)?.count ?? 0
                secure.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: count))
                secure.typeText(password)
            }
            app.buttons["spark-auth-submit"].tap()
            XCTAssertTrue(app.buttons["spark-compose"].waitForExistence(timeout: 40))
            dismissSavePassword()
        }
        func publishedRow() -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'spark-post-' AND label CONTAINS %@", label)).firstMatch
        }
        func submit(_ text: String) {
            let field = app.textViews["spark-body"]
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.tap(); field.typeText(text)
            app.buttons["spark-publish"].tap()
        }
        func waitVote(_ key: String, _ value: String) {
            let predicate = NSPredicate(format: "value == %@ AND enabled == true", value)
            let expect = XCTNSPredicateExpectation(predicate: predicate, object: app.buttons[key])
            XCTAssertEqual(XCTWaiter.wait(for: [expect], timeout: 25), .completed)
        }
        XCTAssertTrue(app.staticTexts["cats&dogs"].waitForExistence(timeout: 15))
        shot("firebase-register")
        enterCredentials(register: true)
        if let crossPost = env["CATS_SPARK_PEER_POST"] {
            let peer = app.buttons["spark-post-" + crossPost]
            XCTAssertTrue(peer.waitForExistence(timeout: 30)); peer.tap()
            app.buttons["spark-reply"].tap(); submit("iOS reply " + label)
            XCTAssertTrue(app.staticTexts["iOS reply " + label].waitForExistence(timeout: 30))
            app.navigationBars.buttons.firstMatch.tap()
        }
        let compose = app.buttons["spark-compose"]
        compose.tap()
        if !app.textViews["spark-body"].waitForExistence(timeout:3) { compose.tap() }
        XCTAssertTrue(app.textViews["spark-body"].waitForExistence(timeout:8))
        var attachedCity: String?
        if let scenario = env["CATS_SPARK_ORIGIN_SCENARIO"] {
            let addCity = app.buttons["origin-add"], removeCity = app.buttons["origin-remove"]
            XCTAssertTrue(addCity.waitForExistence(timeout:8))
            addCity.tap()
            if scenario == "granted" {
                XCTAssertTrue(removeCity.waitForExistence(timeout:23), app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator:" "))
                removeCity.tap(); addCity.tap()
                XCTAssertTrue(removeCity.waitForExistence(timeout:23))
                let preview = app.staticTexts.matching(NSPredicate(format:"identifier == %@ AND label CONTAINS %@", "post-origin", " · ")).allElementsBoundByIndex.first(where: { $0.isHittable })
                attachedCity = try XCTUnwrap(preview).label.components(separatedBy: " · ").last
                XCTAssertFalse((attachedCity ?? "").isEmpty)
            } else {
                XCTAssertTrue(app.staticTexts.containing(NSPredicate(format:"label CONTAINS %@", "尚未获准定位")).firstMatch.waitForExistence(timeout:8))
            }
        }
        submit(label)
        let row = publishedRow()
        XCTAssertTrue(row.waitForExistence(timeout: 40))
        let evidence = XCTAttachment(string: String(row.identifier.dropFirst("spark-post-".count)))
        evidence.name = "firebase-post-id"; evidence.lifetime = .keepAlways; add(evidence)
        row.tap()
        if env["CATS_SPARK_ORIGIN_SCENARIO"] != nil {
            let origins = app.staticTexts.matching(identifier:"post-origin")
            XCTAssertTrue(origins.firstMatch.waitForExistence(timeout:8))
            let origin = try XCTUnwrap(origins.allElementsBoundByIndex.first(where: { $0.isHittable }))
            let parts = origin.label.components(separatedBy: " · ")
            XCTAssertEqual(parts.count, attachedCity == nil ? 2 : 3)
            let model = try XCTUnwrap(parts.first)
            XCTAssertTrue(model.hasPrefix("iPhone") || model.hasPrefix("iPad"))
            if let attachedCity { XCTAssertEqual(parts[1], attachedCity) }
            let minute = try XCTUnwrap(parts.last)
            XCTAssertNotNil(minute.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$"#, options: .regularExpression))
            shot("firebase-origin-" + (env["CATS_SPARK_ORIGIN_SCENARIO"] ?? ""))
        }
        waitVote("spark-like", "未选"); app.buttons["spark-like"].tap(); waitVote("spark-like", "已选")
        app.buttons["spark-dislike"].tap(); waitVote("spark-dislike", "已选"); waitVote("spark-like", "未选")
        app.buttons["spark-dislike"].tap(); waitVote("spark-dislike", "未选")
        app.buttons["spark-reply"].tap(); submit("iOS comment " + label)
        XCTAssertTrue(app.staticTexts["iOS comment " + label].waitForExistence(timeout: 40))
        shot("firebase-ios-post")
        app.terminate(); app.launch()
        XCTAssertTrue(publishedRow().waitForExistence(timeout: 40))
        app.buttons["spark-profile"].tap()
        app.buttons["spark-signout"].tap()
        XCTAssertTrue(app.textFields["spark-email"].waitForExistence(timeout: 10))
        enterCredentials(register: false)
        XCTAssertTrue(publishedRow().waitForExistence(timeout: 40))
        app.buttons["spark-profile"].tap()
        app.buttons["spark-signout"].tap()
        XCTAssertTrue(app.textFields["spark-email"].waitForExistence(timeout: 10))
    }
}
