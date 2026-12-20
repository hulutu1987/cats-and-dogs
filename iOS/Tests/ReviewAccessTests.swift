import UIKit
import XCTest

extension MobileFlowTests {
  @MainActor func testGuestPoliciesRegistrationReportAndDeletion() async throws {
    continueAfterFailure = false
    let suffix = UUID().uuidString.prefix(7).lowercased()
    let email = "policy-" + suffix + "@catsdogs.example"
    let password = "Garden-" + suffix + "!"
    let actor = try await call("auth/register", "POST", [
      "name": "社区读者", "email": "post-" + email, "password": password, "deviceClass": peerDeviceClass,
    ])
    let author = try XCTUnwrap(actor["token"] as? String)
    addTeardownBlock { [self] in _ = try await call("me", "DELETE", ["password": password], token: author) }
    let post = try await call("posts", "POST", [
      "text": "清晨的街角花园", "visibility": "public", "requestId": UUID().uuidString,
    ], token: author)
    let postID = try XCTUnwrap(post["id"] as? String)
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()

    func reveal(_ element: XCUIElement) {
      for _ in 0..<5 where !element.exists || !element.isHittable { app.swipeUp() }
    }
    func take(_ name: String) {
      let attachment = XCTAttachment(screenshot: app.screenshot())
      attachment.name = "review-" + name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    let login = app.buttons["auth-submit"]
    XCTAssertTrue(login.waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["cats&dogs"].exists)
    XCTAssertEqual(login.label, "登录 cats&dogs")
    XCTAssertFalse(app.switches["accept-community-rules"].exists)
    for (page, title) in [("privacy", "隐私政策"), ("terms", "社区条款"), ("support", "联系支持")] {
      let entry = app.buttons["auth-" + page]
      reveal(entry)
      entry.tap()
      XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
      if page == "privacy" { take("guest-privacy") }
      if page == "support" { XCTAssertTrue(app.buttons["open-support-web"].exists); take("guest-support") }
      app.buttons["policy-done"].tap()
    }

    let register = app.buttons["注册"]
    if !register.isHittable { app.swipeDown() }
    register.tap()
    let user = app.textFields["auth-email"]
    user.tap(); user.typeText(email)
    let name = app.textFields["auth-name"]
    name.tap(); name.typeText("松岸")
    let pwd = app.secureTextFields["auth-password"]
    pwd.tap(); pwd.typeText(password + "\n")
    let agree = app.switches["accept-community-rules"]
    reveal(agree)
    XCTAssertFalse(login.isEnabled)
    agree.tap()
    XCTAssertTrue(login.isEnabled)
    reveal(login); login.tap()
    let recovery = app.buttons["我已保存"]
    XCTAssertTrue(recovery.waitForExistence(timeout: 10))
    recovery.tap()
    let row = app.buttons["post-" + postID]
    XCTAssertTrue(row.waitForExistence(timeout: 8))
    app.terminate(); app.launch()
    XCTAssertTrue(row.waitForExistence(timeout: 10))

    let peer = try await call("auth/login", "POST", [
      "email": email, "password": password, "deviceClass": peerDeviceClass,
    ])
    let token = try XCTUnwrap(peer["token"] as? String)
    let menu = app.buttons["帖子操作"].firstMatch
    menu.tap()
    app.buttons["举报帖子"].tap()
    XCTAssertTrue(app.navigationBars["举报内容"].waitForExistence(timeout: 5))
    app.buttons["提交举报"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["report-receipt"].waitForExistence(timeout: 6))
    take("report-receipt")
    app.buttons["完成"].tap()

    primaryTab("我", in: app).tap()
    let general = app.buttons["open-settings"]
    reveal(general); general.tap()
    let settings = app.buttons["账号设置"]
    reveal(settings); settings.tap()
    let policy = app.buttons["account-privacy"]
    reveal(policy); policy.tap()
    XCTAssertTrue(app.navigationBars["隐私政策"].waitForExistence(timeout: 5))
    app.buttons["policy-done"].tap()
    let remove = app.buttons["删除账号"]
    reveal(remove); remove.tap()
    let secret = app.secureTextFields["delete-password"]
    reveal(secret); secret.tap(); secret.typeText(password + "\n")
    let permanently = app.buttons["永久删除"]
    XCTAssertTrue(permanently.waitForExistence(timeout: 4))
    take("account-deletion")
    permanently.tap()
    XCTAssertTrue(app.buttons["auth-submit"].waitForExistence(timeout: 10))
    var req = URLRequest(url: endpoint.appendingPathComponent("me"))
    req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    let (_, response) = try await URLSession.shared.data(for: req)
    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 401)
  }
}

extension MobileFlowTests {
  @MainActor func testGuestSupportWebForm() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["CATS_DOGS_REVIEW_WEB"] == "1"
      && ["localhost", "127.0.0.1"].contains(endpoint.host ?? ""), "独立支持服务测试。")
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    let link = app.buttons["auth-support"]
    XCTAssertTrue(link.waitForExistence(timeout: 10)); link.tap()
    app.buttons["open-support-web"].tap()
    let field = app.webViews.textViews.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 15))
    // Safari hosts these controls in another process. The web element can report
    // focus before it accepts key events, so type through the focused application.
    func fill(_ input: XCUIElement, with value: String) {
      input.tap()
      if !app.keyboards.firstMatch.waitForExistence(timeout: 2) {
        input.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
      }
      app.typeText(value)
      let populated = NSPredicate(format: "value == %@", value)
      XCTAssertEqual(XCTWaiter.wait(for: [
        XCTNSPredicateExpectation(predicate: populated, object: input)
      ], timeout: 6), .completed)
    }
    fill(field, with: "支持页面联调，请协助检查回执查询。")
    let submit = app.webViews.buttons["提交工单"]
    submit.tap()
    let heading = app.webViews.staticTexts["工单已收到"]
    XCTAssertTrue(heading.waitForExistence(timeout: 10))
    let receipt = app.webViews.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[A-Za-z0-9_-]{25,100}")).firstMatch
    XCTAssertTrue(receipt.exists)
    let code = receipt.label
    app.webViews.links["联系支持"].tap()
    let codeField = app.webViews.textFields.firstMatch
    XCTAssertTrue(codeField.waitForExistence(timeout: 6))
    for _ in 0..<3 where !codeField.isHittable {
      app.swipeUp(velocity: .slow)
      // A tap during WebKit's inertial scrolling only stops the scroll.
      try await Task.sleep(for: .milliseconds(550))
    }
    fill(codeField, with: code)
    app.webViews.buttons["查询工单"].tap()
    XCTAssertTrue(app.webViews.staticTexts["工单进度"].waitForExistence(timeout: 8))
    app.webViews.buttons["永久删除这张工单"].tap()
    XCTAssertTrue(app.webViews.staticTexts["工单已删除"].waitForExistence(timeout: 8))
  }
}

extension MobileFlowTests {
  @MainActor func testPendingMediaAndProfileReporting() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["CATS_DOGS_REVIEW_MEDIA"] == "1", "需启用媒体预审的独立测试库。")
    continueAfterFailure = false
    let suffix = UUID().uuidString.prefix(6).lowercased()
    let email = "moderate-" + suffix + "@catsdogs.example"
    let password = "Review-" + suffix + "!"
    let owner = try await call("auth/register", "POST", [
      "name": "海棠", "email": email, "password": password, "deviceClass": peerDeviceClass,
    ])
    let other = try await call("auth/register", "POST", [
      "name": "采青", "email": "other-" + email, "password": password, "deviceClass": peerDeviceClass,
    ])
    let own = try XCTUnwrap(owner["token"] as? String), peer = try XCTUnwrap(other["token"] as? String)
    addTeardownBlock { [self] in
      _ = try await call("me", "DELETE", ["password": password], token: peer)
      _ = try await call("me", "DELETE", ["password": password], token: own)
    }
    let image = UIGraphicsImageRenderer(size: .init(width: 80, height: 60)).pngData { content in
      UIColor.systemTeal.setFill(); content.fill(.init(x: 0, y: 0, width: 80, height: 60))
    }
    let post = try await call("posts", "POST", [
      "requestId": UUID().uuidString, "text": "湖边的纸船", "visibility": "public", "imageBase64": image.base64EncodedString(),
    ], token: own)
    XCTAssertEqual(post["moderationStatus"] as? String, "pending")
    let postID = try XCTUnwrap(post["id"] as? String)
    let live = try await call("posts", "POST", [
      "requestId": UUID().uuidString, "text": "读者分享读书笔记", "visibility": "public",
    ], token: peer)
    let liveID = try XCTUnwrap(live["id"] as? String)
    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let audio = try Data(contentsOf: docs.appendingPathComponent("community-fixtures/narration.m4a"))
    let voice = try await call("posts/" + liveID + "/comments", "POST", [
      "requestId": UUID().uuidString, "text": "海边散步", "audioBase64": audio.base64EncodedString(),
    ], token: own)
    XCTAssertEqual(voice["moderationStatus"] as? String, "pending")
    let visible = try await call("posts/" + liveID + "/comments", "GET", token: peer)
    XCTAssertEqual((visible["items"] as? [[String: Any]])?.count, 0)
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    let field = app.textFields["auth-email"]
    XCTAssertTrue(field.waitForExistence(timeout: 10)); field.tap(); field.typeText(email)
    let secret = app.secureTextFields["auth-password"]
    secret.tap(); secret.typeText(password + "\n")
    let visiblePost = app.buttons["post-" + liveID]
    XCTAssertTrue(visiblePost.waitForExistence(timeout: 8)); app.terminate(); app.launch()
    XCTAssertTrue(visiblePost.waitForExistence(timeout: 8))
    visiblePost.tap()
    let pending = app.staticTexts["待审核，仅自己可见"].firstMatch
    for _ in 0..<3 where !pending.isHittable { app.swipeUp() }
    XCTAssertTrue(pending.exists)
    navigateBack(in: app)
    app.buttons["author-for-post-" + liveID].tap()
    let profileActions = app.buttons["作者操作"]
    // This menu is added only when the public profile request completes.
    XCTAssertTrue(profileActions.waitForExistence(timeout: 8), "未找到主页操作")
    profileActions.tap(); app.buttons["举报个人资料"].tap()
    app.buttons["提交举报"].tap()
    XCTAssertTrue(app.descendants(matching: .any)["report-receipt"].waitForExistence(timeout: 6))
    app.buttons["完成"].tap()
    primaryTab("我", in: app).tap()
    app.buttons["我的帖子"].tap()
    let mine = app.buttons["post-" + postID]
    XCTAssertTrue(mine.waitForExistence(timeout: 6))
    XCTAssertTrue(mine.label.contains("待审核"))
    mine.tap()
    XCTAssertTrue(pending.waitForExistence(timeout: 6))
    XCTAssertFalse(app.descendants(matching: .any)["comment-text"].firstMatch.exists)
    let proof = XCTAttachment(screenshot: app.screenshot())
    proof.name = "review-pending-media"; proof.lifetime = .keepAlways; add(proof)
  }
}
