import UIKit
import XCTest

extension MobileFlowTests {
  @MainActor func testPublicProfileReaderScoreAndRevocation() async throws {
    continueAfterFailure = false
    let suffix = String(UUID().uuidString.prefix(8)).lowercased()
    let password = "Coast-" + suffix
    let authorEmail = suffix + "a@profile.example"
    let readerEmail = suffix + "b@profile.example"
    let a = try await call(
      "auth/register", "POST",
      ["email": authorEmail, "password": password, "name": "沈屿", "deviceClass": peerDeviceClass])
    let b = try await call(
      "auth/register", "POST",
      ["email": readerEmail, "password": password, "name": "叶岚", "deviceClass": peerDeviceClass])
    let authorToken = try XCTUnwrap(a["token"] as? String)
    let readerToken = try XCTUnwrap(b["token"] as? String)
    addTeardownBlock { [self] in
      _ = try await call("me", "DELETE", ["password": password], token: authorToken)
      _ = try await call("me", "DELETE", ["password": password], token: readerToken)
    }
    _ = try await call("me", "PATCH", ["name": "沈屿", "bio": "用颜色记下沿岸的风景。"], token: authorToken)
    let firstPost = try await createFixturePost(
      ["requestId": UUID().uuidString, "text": "沿岸手记", "visibility": "public"], token: authorToken)
    let offscreen = try XCTUnwrap(firstPost["id"] as? String)
    let hiddenPost = try await createFixturePost( ["requestId": UUID().uuidString, "text": String(repeating: "雨后的小路\n",count:40), "visibility": "public"],
      token: authorToken)
    var body = ["requestId": UUID().uuidString, "text": "海岸写生：浅滩上的一抹晴蓝。", "visibility": "public"]
    if hasFixtureReviewer { body["imageBase64"] = try coastFixture() }
    let recentPost = try await createFixturePost(body, token: authorToken)
    let hidden = try XCTUnwrap(hiddenPost["id"] as? String)
    let recent = try XCTUnwrap(recentPost["id"] as? String)
    if hasFixtureReviewer { try await awaitPublished(recent, author: authorToken) }
    _ = try await createFixturePost(
      ["requestId": UUID().uuidString, "text": "私人手稿", "visibility": "private", "kind":"long",
       "articleTitle":"私人标题", "articleLead":"私人前文",
       "attachments":[["kind":"image","dataBase64":try coastFixture()]]],
      token: authorToken)
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    try await profileLogin(app, email: readerEmail, password: password)
    let avatar = app.buttons["author-for-post-" + recent]
    XCTAssertTrue(avatar.waitForExistence(timeout: 8))
    // Local score must come from the genuine 2 s visible-feed impression, without a comment or reaction.
    var score = 0, views = 0
    for _ in 0..<25 {
      let reader = try await call("me", "GET", token: readerToken)
      score = (reader["score"] as? [String: Any])?["value"] as? Int ?? 0
      let post = try await call("posts/" + recent, "GET", token: readerToken)
      views = post["viewCount"] as? Int ?? 0
      if score > 0 && views == 1 { break }
      try await Task.sleep(for: .milliseconds(400))
    }
    XCTAssertGreaterThan(score, 0)
    let unseen = try await call("posts/" + offscreen, "GET", token: readerToken)
    XCTAssertEqual(unseen["viewCount"] as? Int, 0, "在同页预取但没有滚到的帖子不能算作阅读")
    if views == 0 {
      let rendered = XCTAttachment(screenshot: app.screenshot())
      rendered.name = "未计阅读时的真实时间线"
      add(rendered)
      let layout = XCTAttachment(string: app.scrollViews.firstMatch.debugDescription)
      layout.name = "时间线及帖子位置"
      add(layout)
    }
    XCTAssertEqual(views, 1)
    avatar.tap()
    let title = app.navigationBars["个人主页"]
    if !title.waitForExistence(timeout: 3), avatar.isHittable { avatar.tap() }
    XCTAssertTrue(title.waitForExistence(timeout: 6))
    let count = app.descendants(matching: .any)["profile-stat-公开发布"]
    XCTAssertTrue(count.waitForExistence(timeout: 6))
    XCTAssertEqual(count.value as? String, "3")
    XCTAssertFalse(app.staticTexts["私人手稿"].exists)
    let first = app.buttons["profile-post-" + recent]
    XCTAssertTrue(first.waitForExistence(timeout: 6))
    let image = XCTAttachment(screenshot: app.screenshot())
    image.name = "公开主页含发布统计近30天综合分与图文"
    image.lifetime = .keepAlways
    add(image)
    first.tap()
    XCTAssertTrue(app.navigationBars["帖子详情"].waitForExistence(timeout: 6))
    _ = try await call("posts/" + hidden, "PATCH", ["visibility": "private"], token: authorToken)
    navigateBack(in: app)
    let reduced = NSPredicate(format: "value == %@", "2")
    let rule = XCTNSPredicateExpectation(predicate: reduced, object: count)
    await fulfillment(of: [rule], timeout: 17)
    XCTAssertFalse(app.buttons["profile-post-" + hidden].exists)

    let enabled = try await call("me/profile-link", "POST", [:], token: readerToken)
    let token = try XCTUnwrap(enabled["token"] as? String)
    let url = try XCTUnwrap(URL(string: "catsdogs://profile/" + token))
    app.terminate()
    let old = try await call(
      "auth/login", "POST",
      [
        "email": readerEmail, "password": password,
        "deviceClass": UIDevice.current.userInterfaceIdiom == .pad ? "tablet" : "phone",
      ])
    _ = try await call("auth/logout", "POST", [:], token: try XCTUnwrap(old["token"] as? String))
    app.launch()
    XCTAssertTrue(app.textFields["auth-email"].waitForExistence(timeout: 8))
    app.open(url)
    try await profileLogin(app, email: authorEmail, password: password)
    XCTAssertTrue(title.waitForExistence(timeout: 8))
    XCTAssertTrue(count.waitForExistence(timeout: 6))
    XCTAssertEqual(count.value as? String, "0")
    let points = app.descendants(matching: .any)["profile-score"].firstMatch
    XCTAssertTrue(points.waitForExistence(timeout: 6))
    XCTAssertNotEqual(points.label, "暂无评分")
    let readerImage = XCTAttachment(screenshot: app.screenshot())
    readerImage.name = "读者零发帖的公开主页"
    readerImage.lifetime = .keepAlways
    add(readerImage)
    _ = try await call("me/profile-link", "DELETE", token: readerToken)
    app.open(url)
    XCTAssertTrue(app.staticTexts["公开主页暂不可用"].waitForExistence(timeout: 12))
    XCTAssertFalse(app.descendants(matching: .any)["profile-score"].exists)
  }

  @MainActor func testSharedProfileLink() async throws {
    try XCTSkipUnless(endpoint.host == "127.0.0.1" && ProcessInfo.processInfo.environment["CATS_DOGS_DESIGN_QA"] == "1",
                      "使用隔离的分享测试服务。")
    continueAfterFailure = false
    let suffix = UUID().uuidString.prefix(8).lowercased()
    let reader = "visit-" + suffix + "@catsdogs.example", password = "Link-" + suffix + "-42!"
    func account(_ name: String, _ email: String) async throws -> String {
      let result = try await call("auth/register", "POST", [
        "name": name, "email": email, "password": password, "deviceClass": peerDeviceClass])
      let token = try XCTUnwrap(result["token"] as? String)
      addTeardownBlock { [self] in
        _ = try await call("me", "DELETE", ["password": password], token: token)
      }
      return token
    }
    let owner = try await account("春日橘猫", "profile-" + suffix + "@catsdogs.example")
    _ = try await account("看海", reader)
    let link = try await call("me/profile-link", "POST", [:], token: owner)
    let token = try XCTUnwrap(link["token"] as? String)
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    try await profileLogin(app, email: reader, password: password)
    let home = app.descendants(matching: .any)["timeline-brand"].firstMatch
    XCTAssertTrue(home.waitForExistence(timeout: 10))
    app.open(try XCTUnwrap(URL(string: "catsdogs://profile/" + token)))
    XCTAssertTrue(app.navigationBars["个人主页"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["春日橘猫"].waitForExistence(timeout: 8))
    let capture = XCTAttachment(screenshot: app.screenshot())
    capture.name = "shared-profile"
    capture.lifetime = .keepAlways
    add(capture)
    navigateBack(in: app)
  }

  @MainActor func profileLogin(_ app: XCUIApplication, email: String, password: String)
    async throws
  {
    let emailField = app.textFields["auth-email"]
    XCTAssertTrue(emailField.waitForExistence(timeout: 10))
    emailField.tap()
    emailField.typeText(email)
    let pass = app.secureTextFields["auth-password"]
    pass.tap()
    pass.typeText(password)
    app.buttons["auth-submit"].tap()
    let presented = app.buttons.matching(
      NSPredicate(format: "label IN %@", ["以后", "稍后", "Not Now"])
    ).firstMatch
    let system = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons.matching(
      NSPredicate(format: "label IN %@", ["以后", "稍后", "Not Now"])
    ).firstMatch
    if presented.waitForExistence(timeout: 3) || system.exists {
      for _ in 0..<4 {
        let button = system.exists ? system : presented
        guard button.exists else { break }
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        try await Task.sleep(for: .milliseconds(550))
      }
      XCTAssertFalse(presented.exists || system.exists)
    }
  }
}

extension MobileFlowTests {
  @MainActor func testEditableProfileAndPrivateControls() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["CATS_DOGS_EDITOR_QA"] == "1" && endpoint.host == "127.0.0.1",
                      "仅在临时测试服务上验证资料与屏蔽关系。")
    continueAfterFailure = false
    let suffix = UUID().uuidString.prefix(6).lowercased()
    let email = "profile-" + suffix + "@catsdogs.example"
    let password = "Profile74-" + suffix
    func create(_ nickname: String, _ address: String) async throws -> (id:String, token:String) {
      let reply = try await call("auth/register","POST",["name":nickname,"email":address,"password":password,"deviceClass":peerDeviceClass])
      let token = try XCTUnwrap(reply["token"] as? String)
      addTeardownBlock { [self] in _ = try await call("me","DELETE",["password":password],token:token) }
      return (try XCTUnwrap((reply["user"] as? [String:Any])?["id"] as? String),token)
    }
    let selfUser = try await create("Sky", email)
    let peer = try await create("Skylark", "other-" + email)
    _ = try await call("blocks","POST",["userId":peer.id],token:selfUser.token)
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
    app.launch()
    let user = app.textFields["auth-email"]
    XCTAssertTrue(user.waitForExistence(timeout:12))
    user.tap(); user.typeText(email)
    let pw = app.secureTextFields["auth-password"]
    pw.tap(); pw.typeText(password + "\n")
    XCTAssertTrue(app.buttons["new-post"].waitForExistence(timeout:10))
    openBottomEditor(in: app)
    primaryTab("我", in: app).tap()
    let editor = app.buttons["编辑个人资料"]
    XCTAssertTrue(editor.waitForExistence(timeout:8)); editor.tap()
    let field = app.textFields["profile-name"]
    XCTAssertTrue(field.waitForExistence(timeout:5)); field.tap()
    field.typeText("lark")
    let taken = app.descendants(matching:.any)["nickname-taken"].firstMatch
    XCTAssertTrue(taken.waitForExistence(timeout:6))
    let save = app.buttons["save-profile"]
    XCTAssertFalse(save.isEnabled)
    field.typeText("Seven")
    XCTAssertTrue(app.descendants(matching:.any)["nickname-available"].firstMatch.waitForExistence(timeout:6))
    let city = app.textFields["profile-city"]
    for _ in 0..<3 where !city.isHittable { app.swipeUp() }
    city.tap(); city.typeText("Paris")
    let site = app.textFields["profile-website"]
    for _ in 0..<3 where !site.isHittable { app.swipeUp() }
    site.tap(); site.typeText("https://example.org/sky")
    XCTAssertTrue(save.isEnabled)
    save.tap()
    XCTAssertTrue(editor.waitForExistence(timeout:10))
    let actual = try await call("me","GET", token:selfUser.token)
    XCTAssertEqual(actual["name"] as? String, "SkylarkSeven")
    XCTAssertEqual(actual["city"] as? String, "Paris")
    XCTAssertEqual(actual["website"] as? String, "https://example.org/sky")
    let settings = app.buttons["open-settings"]
    for _ in 0..<5 where !settings.isHittable { app.swipeUp() }
    settings.tap()
    let clear = app.buttons["settings-clear-cache"]
    XCTAssertTrue(clear.waitForExistence(timeout:5))
    clear.tap(); app.buttons["确认清理"].tap()
    XCTAssertTrue(app.descendants(matching:.any)["cache-cleared"].firstMatch.waitForExistence(timeout:6))
    app.buttons["settings-blocks"].tap()
    let unblock = app.buttons["unblock-" + peer.id]
    XCTAssertTrue(unblock.waitForExistence(timeout:5)); unblock.tap()
    app.buttons["确认移出"].tap()
    XCTAssertTrue(app.staticTexts["黑名单为空"].waitForExistence(timeout:6))
    let blocks = try await call("blocks","GET",token:selfUser.token)
    XCTAssertEqual((blocks["items"] as? [Any])?.count,0)
  }
}
