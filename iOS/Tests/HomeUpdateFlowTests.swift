import XCTest

extension MobileFlowTests {
  #if targetEnvironment(simulator)
  /// Run with a disposable loopback database and a clean simulator. The second
  /// account only publishes via the API. All reading and navigation are UI actions.
  @MainActor func testHomeUpdatesAndRepeatedPulls() async throws {
    try XCTSkipUnless(endpoint.host == "127.0.0.1" && hasFixtureReviewer &&
      ProcessInfo.processInfo.environment["CATS_DOGS_HOME_UPDATES_QA"] == "1")
    continueAfterFailure = false
    let suffix = String(UUID().uuidString.prefix(7)).lowercased()
    let password = "Island-" + suffix + "!"
    let email = "reader-" + suffix + "@home.example"
    func account(_ email: String, _ name: String) async throws -> (id: String, token: String) {
      let result = try await call("auth/register", "POST", [
        "name": name, "email": email, "password": password, "deviceClass": peerDeviceClass
      ])
      let token = try XCTUnwrap(result["token"] as? String)
      let id = try XCTUnwrap((result["user"] as? [String: Any])?["id"] as? String)
      addTeardownBlock { [self] in _ = try await call("me", "DELETE", ["password": password], token: token) }
      return (id, token)
    }
    let reader = try await account(email, "豆沙")
    let author = try await account("author-" + suffix + "@home.example", "青柚")
    func publish(_ text: String) async throws -> String {
      let result = try await createFixturePost([
        "text": text, "visibility": "public", "requestId": UUID().uuidString
      ], token: author.token)
      return try XCTUnwrap(result["id"] as? String)
    }
    let old = try await publish("海边的咖啡店开门了。")
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchEnvironment["CATS_DOGS_HOME_UPDATES_QA"] = "1"
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    try await profileLogin(app, email: email, password: password)
    let feed = app.scrollViews["home-feed"].firstMatch
    let updates = app.buttons["home-updates"].firstMatch
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = "home-" + name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func pull(_ count: Int) {
      let start = feed.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.28))
      let end = feed.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.86))
      start.press(forDuration: 0.07, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.18)
      let completed = app.scrollViews.matching(
        NSPredicate(format: "identifier == %@ AND value == %@", "home-feed", "pull-" + String(count))
      ).firstMatch
      XCTAssertTrue(completed.waitForExistence(timeout: 8), "未完成第 \(count) 次手动下拉刷新")
    }
    func checkDetail(_ text: String) {
      XCTAssertTrue(app.navigationBars["帖子详情"].waitForExistence(timeout: 8))
      XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 6))
    }
    let authorButton = app.buttons["author-for-post-" + old]
    XCTAssertTrue(authorButton.waitForExistence(timeout: 8))
    XCTAssertFalse(updates.exists)
    authorButton.tap()
    let follow = app.buttons["follow-" + author.id]
    XCTAssertTrue(follow.waitForExistence(timeout: 8))
    XCTAssertEqual(follow.label, "关注")
    follow.tap()
    XCTAssertTrue(follow.wait(for: \.label, toEqual: "已关注", timeout: 8))
    navigateBack(in: app)
    XCTAssertTrue(feed.waitForExistence(timeout: 8))
    XCTAssertTrue(authorButton.waitForExistence(timeout: 8))
    XCTAssertFalse(updates.exists, "刚关注时不应提示对方以前发布的帖子")
    capture("baseline")

    let fresh = "天放晴了，沿着海岸走走吧。"
    let post = try await publish(fresh)
    XCTAssertTrue(updates.waitForExistence(timeout: 10), "前台无需手动刷新也应收到提示")
    XCTAssertTrue(updates.isHittable)
    let before = updates.label
    XCTAssertEqual(before, "有新帖，刷新并查看")
    XCTAssertFalse(before.contains("青柚"))
    capture("pending")
    for round in 1...2 {
      pull(round)
      XCTAssertTrue(app.buttons["post-" + post].waitForExistence(timeout: 5))
      XCTAssertTrue(updates.exists)
      XCTAssertEqual(updates.label, before, "下拉不能丢失或重复累计待查看的帖子")
    }
    capture("twice")
    let singleWidth = updates.frame.width
    func addAuthor(_ name: String, _ tag: String) async throws -> String {
      let other = try await account("stack-" + tag + "-" + suffix + "@home.example", name)
      let previous = try await createFixturePost([
        "text": "散步日记 " + tag, "visibility": "public", "requestId": UUID().uuidString
      ], token: other.token)
      let context = try XCTUnwrap(previous["id"] as? String)
      _ = try await call("users/" + other.id + "/follow", "PUT", ["postId":context], token: reader.token)
      let added = try await createFixturePost([
        "text": "清晨的第一缕阳光。" + tag, "visibility": "public", "requestId": UUID().uuidString
      ], token: other.token)
      return try XCTUnwrap(added["id"] as? String)
    }
    let second = try await addAuthor("豆花", "0")
    XCTAssertTrue(app.buttons["post-" + second].waitForExistence(timeout: 8))
    XCTAssertEqual(updates.label, before)
    XCTAssertGreaterThan(updates.frame.width, singleWidth + 10)
    let third = try await addAuthor("小橘", "1")
    XCTAssertTrue(app.buttons["post-" + third].waitForExistence(timeout: 8))
    XCTAssertEqual(updates.label, before)
    XCTAssertGreaterThan(updates.frame.width, singleWidth + 30)
    capture("stack")
    updates.tap()
    checkDetail("清晨的第一缕阳光。1")
    capture("opened")
    navigateBack(in: app)
    XCTAssertTrue(feed.waitForExistence(timeout: 8))
    XCTAssertTrue(app.buttons["post-" + third].waitForExistence(timeout: 6))
    XCTAssertFalse(updates.exists)
    let current = try XCTUnwrap((feed.value as? String)?.split(separator: "-").last.flatMap { Int($0) })
    pull(current + 1)
    XCTAssertFalse(updates.exists, "已打开的提示不能在下一次下拉后重现")
    capture("consumed")

    // A direct tap on the post must consume the same pending entry.
    let next = "回程时遇见了一只橘猫。"
    let nextID = try await publish(next)
    XCTAssertTrue(updates.waitForExistence(timeout: 10))
    let direct = app.buttons["post-" + nextID]
    XCTAssertTrue(direct.waitForExistence(timeout: 6))
    direct.tap()
    checkDetail(next)
    navigateBack(in: app)
    XCTAssertTrue(feed.waitForExistence(timeout: 8))
    XCTAssertTrue(direct.waitForExistence(timeout: 6))
    XCTAssertFalse(updates.exists)
    let me = try await call("me", "GET", token: reader.token)
    XCTAssertEqual(me["id"] as? String, reader.id)
  }
  #endif
}
