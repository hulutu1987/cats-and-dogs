import UIKit
import XCTest

final class MobileFlowTests: XCTestCase {
  var hasFixtureReviewer: Bool {
    ProcessInfo.processInfo.environment["CATS_DOGS_REVIEWED_FIXTURES"] == "1"
  }

  func coastFixture() throws -> String {
    let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "art_coast", withExtension: "png"))
    return try Data(contentsOf: url).base64EncodedString()
  }

  func awaitPublished(_ post: String, author: String, voice: String? = nil) async throws {
    for _ in 0..<80 {
      if let voice {
        let page = try await call("posts/" + post + "/comments", "GET", token: author)
        let row = (page["items"] as? [[String: Any]])?.first { $0["id"] as? String == voice }
        if row?["moderationStatus"] as? String == "published" { return }
      } else {
        let row = try await call("posts/" + post, "GET", token: author)
        if row["moderationStatus"] as? String == "published" { return }
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    XCTFail("公开媒体仍在等待审核。请用 review_test_server.py 提供配套的已审核测试素材。")
  }
  @MainActor func primaryTab(_ title: String, in app: XCUIApplication) -> XCUIElement {
    let bottomButton = app.buttons["bottom-tab-" + title]
    if bottomButton.exists { return bottomButton }
    if UIDevice.current.userInterfaceIdiom == .pad {
      // Floating iPad tabs can be exposed as cells without a TabBar parent.
      let cell = app.cells.matching(NSPredicate(format: "label == %@", title)).firstMatch
      if cell.exists { return cell }
      return app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title))
        .firstMatch
    }
    return app.tabBars.buttons[title].firstMatch
  }

  @MainActor func navigateBack(in app: XCUIApplication) {
    let sideBarBack = app.buttons["BackButton"].firstMatch
    if sideBarBack.exists && sideBarBack.isHittable {
      sideBarBack.tap()
    } else {
      app.navigationBars.buttons.firstMatch.tap()
    }
  }

  @MainActor var peerDeviceClass: String {
    UIDevice.current.userInterfaceIdiom == .pad ? "phone" : "tablet"
  }
  let endpoint = URL(
    string: ProcessInfo.processInfo.environment["CATS_DOGS_TEST_URL"] ?? "http://127.0.0.1:8787/v1")!
  func call(_ path: String, _ method: String, _ body: [String: Any]? = nil, token: String? = nil)
    async throws
    -> [String: Any]
  {
    var request = URLRequest(url: endpoint.appendingPathComponent(path))
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
    if var body {
      if path == "auth/register" {
        body["termsVersion"] = "2026-12-17.3"
        body["privacyVersion"] = "2026-12-17.3"
      }
      request.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    let (data, response) = try await URLSession.shared.data(for: request)
    let decoded = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    let status = (response as! HTTPURLResponse).statusCode
    XCTAssertTrue(
      (200...299).contains(status),
      "\(method) \(path), HTTP \(status), \(decoded["error"] as? String ?? "")")
    return decoded
  }

  func createFixturePost(_ values: [String: Any], token: String) async throws -> [String: Any] {
    let kind = values["kind"] as? String ?? "standard"
    let offer = try await call("posts/quote", "POST", ["kind": kind], token: token)
    XCTAssertEqual(offer["allowed"] as? Bool, true)
    return try await call("posts", "POST", values, token:token)
  }

  @MainActor func testTwoAccountPostNotificationAndConnections() async throws {
    continueAfterFailure = false
    let suffix = String(UUID().uuidString.prefix(8)).lowercased()
    let pass = "Autumn" + suffix + "!"
    let email = suffix + "a@catsdogs.example"
    let accountA = try await call(
      "auth/register", "POST",
      ["email": email, "password": pass, "name": "Test Reader", "deviceClass": peerDeviceClass])
    let accountB = try await call(
      "auth/register", "POST",
      [
        "email": suffix + "b@catsdogs.example", "password": pass, "name": "Test Author",
        "deviceClass": peerDeviceClass,
      ])
    let a = try XCTUnwrap(accountA["token"] as? String)
    let b = try XCTUnwrap(accountB["token"] as? String)
    addTeardownBlock { [self] in
      _ = try await call("me", "DELETE", ["password": pass], token: a)
      _ = try await call("me", "DELETE", ["password": pass], token: b)
    }
    var body = ["requestId": suffix, "text": "沿海岸散步", "visibility": "public"]
    if hasFixtureReviewer { body["imageBase64"] = try coastFixture() }
    let post = try await call("posts", "POST", body, token: a)
    let postID = try XCTUnwrap(post["id"] as? String)
    if hasFixtureReviewer { try await awaitPublished(postID, author: a) }
    _ = try await call(
      "posts/" + postID + "/comments", "POST", ["requestId": suffix, "text": "潮间水洼"], token: b
    )

    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    let emailField = app.textFields["auth-email"]
    XCTAssertTrue(emailField.waitForExistence(timeout: 12))
    emailField.tap()
    emailField.typeText(email)
    let pwd = app.secureTextFields["auth-password"]
    pwd.tap()
    pwd.typeText(pass)
    app.buttons["auth-submit"].tap()
    XCTAssertTrue(app.buttons["互动通知"].waitForExistence(timeout: 12))
    let feedCard = app.buttons["post-" + postID]
    XCTAssertTrue(feedCard.waitForExistence(timeout: 10))
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let later = springboard.buttons.matching(
      NSPredicate(format: "label IN %@", ["以后", "稍后", "Not Now"])
    ).firstMatch
    let inAppLater = app.buttons.matching(
      NSPredicate(format: "label IN %@", ["以后", "稍后", "Not Now"])
    ).firstMatch
    if later.waitForExistence(timeout: 2) {
      later.tap()
    } else if inAppLater.exists {
      inAppLater.tap()
    }
    feedCard.tap()
    let detailTitle = app.navigationBars["帖子详情"]
    if !detailTitle.waitForExistence(timeout: 3), feedCard.isHittable { feedCard.tap() }
    XCTAssertTrue(detailTitle.waitForExistence(timeout: 8))
    XCTAssertTrue(app.staticTexts["沿海岸散步"].waitForExistence(timeout: 8))
    if hasFixtureReviewer {
      let photo = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "open-photo-")).firstMatch
      XCTAssertTrue(photo.waitForExistence(timeout: 8))
    }
    let reply = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "潮间水洼")
    )
    .firstMatch
    if !reply.waitForExistence(timeout: 2) { app.scrollViews.firstMatch.swipeUp() }
    XCTAssertTrue(reply.waitForExistence(timeout: 5))
    navigateBack(in: app)
    app.buttons["互动通知"].tap()
    let notice = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Test Author"))
      .firstMatch
    XCTAssertTrue(notice.waitForExistence(timeout: 6))
    notice.tap()
    XCTAssertTrue(reply.waitForExistence(timeout: 6))
    navigateBack(in: app)
    navigateBack(in: app)
    for (prefix, reaction) in [("like-", 1), ("dislike-", -1)] {
      app.buttons[prefix + postID].tap()
      let changed = try await call("posts/" + postID, "GET", token: a)
      XCTAssertEqual(changed["myReaction"] as? Int, reaction)
    }
    app.buttons["repost-" + postID].tap()
    let send = app.buttons["确认转发"]
    XCTAssertTrue(send.waitForExistence(timeout: 4))
    send.tap()
    let owner = try XCTUnwrap((accountA["user"] as? [String: Any])?["id"] as? String)
    var repost: String?
    for _ in 0..<20 {
      let page = try await call("posts", "GET", token: a)
      let rows = try XCTUnwrap(page["items"] as? [[String: Any]])
      repost =
        rows.first { $0["originalId"] as? String == postID && $0["authorId"] as? String == owner }?[
          "id"] as? String
      if repost != nil { break }
      try await Task.sleep(for: .milliseconds(150))
    }
    XCTAssertNotNil(repost, "确认后的公开转发出现在同一账号的时间线")
    primaryTab("我", in: app).tap()
    let follow = app.buttons["connections-following"]
    XCTAssertTrue(follow.waitForExistence(timeout: 6))
    follow.tap()
    XCTAssertTrue(app.navigationBars["我的关注"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5))
  }

  @MainActor func testTenWarmReturnsPreserveFeedAnchor() async throws {
    continueAfterFailure = false
    let suffix = String(UUID().uuidString.prefix(6)).lowercased()
    let email = suffix + "@metrics.example"
    let pass = "Local-" + suffix
    let account = try await call(
      "auth/register", "POST",
      ["email": email, "password": pass, "name": "iOS QA", "deviceClass": peerDeviceClass])
    let token = try XCTUnwrap(account["token"] as? String)
    addTeardownBlock { [self] in
      _ = try await call("me", "DELETE", ["password": pass], token: token)
    }
    let media = UIGraphicsImageRenderer(size: CGSize(width: 96, height: 60)).pngData { ctx in
      UIColor.systemTeal.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: 96, height: 60))
    }.base64EncodedString()
    var authors = [token]
    for i in 1...2 {
      let writer = try await call("auth/register","POST",["email":"a"+String(i)+email,"password":pass,
        "name":"画稿 " + String(i) + suffix, "deviceClass":peerDeviceClass])
      let author = try XCTUnwrap(writer["token"] as? String)
      authors.append(author)
      addTeardownBlock { [self] in _ = try await call("me","DELETE",["password":pass],token:author) }
    }
    for index in 0..<8 {
      _ = try await createFixturePost(
        [
          "requestId": UUID().uuidString, "text": "海岸画稿 " + String(index),
          "visibility": "public", "imageBase64": media,
        ], token: authors[index % authors.count])
    }
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    let field = app.textFields["auth-email"]
    XCTAssertTrue(field.waitForExistence(timeout: 8))
    field.tap()
    field.typeText(email)
    let pwd = app.secureTextFields["auth-password"]
    pwd.tap()
    pwd.typeText(pass)
    app.buttons["auth-submit"].tap()
    XCTAssertTrue(app.buttons["new-post"].waitForExistence(timeout: 8))
    let predicate = NSPredicate(format: "label IN %@", ["以后", "稍后", "Not Now"])
    let spring = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons.matching(
      predicate
    ).firstMatch
    if spring.waitForExistence(timeout: 2) {
      spring.tap()
    } else if app.buttons.matching(predicate).firstMatch.exists {
      app.buttons.matching(predicate).firstMatch.tap()
    }
    func centralCard() throws -> XCUIElement {
      let point = app.frame.height * 0.45
      let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'post-'"))
        .allElementsBoundByIndex
      return try XCTUnwrap(
        cards.first(where: { $0.frame.minY < point && $0.frame.maxY > point })
          ?? cards.first(where: { $0.isHittable }))
    }
    let initial = try centralCard().identifier
    for _ in 0..<3 {
      app.scrollViews.firstMatch.swipeUp()
      if try centralCard().identifier != initial { break }
    }
    let card = try centralCard()
    let key = card.identifier
    XCTAssertNotEqual(key, initial, "选取滚动后的帖子作为锚点")
    let anchorY = card.frame.minY
    var durations = [Int]()
    for _ in 0..<10 {
      primaryTab("我", in: app).tap()
      XCTAssertTrue(app.buttons["我的帖子"].waitForExistence(timeout: 5))
      let begin = ProcessInfo.processInfo.systemUptime
      primaryTab("首页", in: app).tap()
      let returned = app.buttons[key]
      XCTAssertTrue(returned.waitForExistence(timeout: 5))
      XCTAssertEqual(returned.frame.minY, anchorY, accuracy: 15)
      durations.append(Int((ProcessInfo.processInfo.systemUptime - begin) * 1000))
    }
    print("CATS_DOGS_XCTEST_TEN_RETURNS_MS", durations)
  }

  /// Host injects the opaque notification via simctl after the runner writes the payload file.
  @MainActor func testSimulatedSystemNotification() async throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["CATS_DOGS_TEST_SIM_PUSH"] == "1", "此用例需要配套的 simctl push。")
    continueAfterFailure = false
    let suffix = String(UUID().uuidString.prefix(8)).lowercased()
    let password = "Sample-" + suffix
    let email = suffix + "a@push.example"
    let a = try await call(
      "auth/register", "POST",
      ["email": email, "password": password, "name": "Push QA A", "deviceClass": peerDeviceClass])
    let b = try await call(
      "auth/register", "POST",
      [
        "email": suffix + "b@push.example", "password": password, "name": "Push QA B",
        "deviceClass": peerDeviceClass,
      ])
    let ta = try XCTUnwrap(a["token"] as? String)
    let tb = try XCTUnwrap(b["token"] as? String)
    addTeardownBlock { [self] in
      _ = try await call("me", "DELETE", ["password": password], token: ta)
      _ = try await call("me", "DELETE", ["password": password], token: tb)
    }
    let post = try await call(
      "posts", "POST",
      ["text": "Notification sample", "visibility": "public", "requestId": suffix], token: ta)
    let postID = try XCTUnwrap(post["id"] as? String)
    _ = try await call(
      "posts/" + postID + "/comments", "POST",
      ["text": "Reply from the coast", "requestId": suffix], token: tb)
    let list = try await call("notifications", "GET", token: ta)
    let notice = try XCTUnwrap((list["items"] as? [[String: Any]])?.first?["id"] as? String)

    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    let field = app.textFields["auth-email"]
    XCTAssertTrue(field.waitForExistence(timeout: 8))
    field.tap()
    field.typeText(email)
    let pwd = app.secureTextFields["auth-password"]
    pwd.tap()
    pwd.typeText(password)
    app.buttons["auth-submit"].tap()
    XCTAssertTrue(app.buttons["互动通知"].waitForExistence(timeout: 8))
    let spring = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let later = NSPredicate(format: "label IN %@", ["以后", "稍后", "Not Now"])
    if spring.buttons.matching(later).firstMatch.waitForExistence(timeout: 2) {
      spring.buttons.matching(later).firstMatch.tap()
    } else if app.buttons.matching(later).firstMatch.exists {
      app.buttons.matching(later).firstMatch.tap()
    }
    app.buttons["互动通知"].tap()
    let enable = app.buttons["开启系统互动通知"]
    if !enable.waitForExistence(timeout: 2) { app.buttons["互动通知"].tap() }
    XCTAssertTrue(enable.waitForExistence(timeout: 6))
    enable.tap()
    let allow = spring.buttons.matching(NSPredicate(format: "label IN %@", ["允许", "Allow"]))
      .firstMatch
    if allow.waitForExistence(timeout: 3) { allow.tap() }
    XCTAssertTrue(app.buttons["关闭此设备系统通知"].waitForExistence(timeout: 8))
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8))
    let title = "cats&dogs QA " + suffix
    let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("ios-notice-test.apns")
    let payload: [String: Any] = [
      "aps": ["alert": ["title": title, "body": "Open test comment " + suffix]],
      "notificationId": notice,
    ]
    try JSONSerialization.data(withJSONObject: payload).write(to: file, options: .atomic)
    let notification = spring.descendants(matching: .any).matching(
      NSPredicate(
        format: "label CONTAINS %@", suffix)
    ).firstMatch
    if !notification.waitForExistence(timeout: 5) {
      let start = spring.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.005))
      let end = spring.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.86))
      start.press(forDuration: 0.12, thenDragTo: end)
    }
    if !notification.waitForExistence(timeout: 4) {
      let bottom = spring.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
      let top = spring.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32))
      bottom.press(forDuration: 0.12, thenDragTo: top)
    }
    XCTAssertTrue(notification.waitForExistence(timeout: 10))
    notification.tap()
    XCTAssertTrue(app.staticTexts["Reply from the coast"].waitForExistence(timeout: 8))
    try? FileManager.default.removeItem(at: file)
  }
}
