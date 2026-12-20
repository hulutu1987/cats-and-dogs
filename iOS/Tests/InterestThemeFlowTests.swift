import XCTest

#if targetEnvironment(simulator)
extension MobileFlowTests {
  /// Requires an empty, disposable Tools/review_test_server.py instance.
  @MainActor func testInterestThemeEditorAcrossCamps() async throws {
    try XCTSkipUnless(
      hasFixtureReviewer && ProcessInfo.processInfo.environment["CATS_DOGS_TEST_URL"] != nil
        && endpoint.scheme == "http" && endpoint.host == "127.0.0.1"
        && endpoint.port != nil && endpoint.path == "/v1",
      "仅在模拟器与独立本机测试服务上验证兴趣配色。")
    continueAfterFailure = false
    let key = String(UUID().uuidString.prefix(8)).lowercased()
    let password = "Harbor-9" + key
    let address = "reader-" + key + "@theme.example"

    @MainActor func register(_ email: String, name: String) async throws -> String {
      let response = try await call("auth/register", "POST", [
        "name": name + key, "email": email, "password": password, "deviceClass": peerDeviceClass,
      ])
      let token = try XCTUnwrap(response["token"] as? String)
      addTeardownBlock { [self] in
        _ = try await call("me", "DELETE", ["password": password], token: token)
      }
      return token
    }
    let reader = try await register(address, name: "小满")
    let author = try await register("author-" + key + "@theme.example", name: "小舟")
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    try await profileLogin(app, email: address, password: password)
    XCTAssertTrue(app.buttons["new-post"].waitForExistence(timeout: 12))
    openBottomEditor(in: app)

    // Create the targets after leaving the feed. A visible post would also count as a read.
    var targets: [String] = []
    for text in ["窗边的猫在晒太阳。", "小狗又带回一片叶子。"] {
      let post = try await createFixturePost([
        "text": text, "requestId": UUID().uuidString, "visibility": "public",
      ], token: author)
      let path = "posts/" + (try XCTUnwrap(post["id"] as? String))
      let comment = try await call(path + "/comments", "POST", [
        "text": "记下今天的小事。", "requestId": UUID().uuidString,
      ], token: author)
      targets.append(path)
      targets.append(path + "/comments/" + (try XCTUnwrap(comment["id"] as? String)))
    }
    @MainActor func capture(_ state: String) {
      let image = XCTAttachment(screenshot: app.screenshot())
      image.name = "interest-editor-" + state
      image.lifetime = .keepAlways
      add(image)
    }
    let published = app.segmentedControls.buttons["已发布"].firstMatch
    let drafts = app.segmentedControls.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", "草稿")).firstMatch
    var previous = Array(repeating: 0, count: targets.count)
    for (camp, cats) in [("balanced", 2), ("cat", 4), ("dog", 0)] {
      for (index, path) in targets.enumerated() {
        let value = index < cats ? 1 : -1
        guard value != previous[index] else { continue }
        _ = try await call(path + "/reaction", "PUT", ["value": value], token: reader)
        previous[index] = value
      }
      let me = try await call("me", "GET", token: reader)
      let affinity = try XCTUnwrap(me["petAffinity"] as? [String: Any])
      XCTAssertEqual(affinity["camp"] as? String, camp)
      XCTAssertEqual(affinity["samples"] as? Int, 4)
      XCTAssertEqual(affinity["cat"] as? Int, cats * 25)
      XCTAssertEqual(affinity["dog"] as? Int, 100 - cats * 25)
      primaryTab("我", in: app).tap()
      let card = app.buttons["pet-affinity"]
      XCTAssertTrue(card.waitForExistence(timeout: 8))
      let percentages = "猫系 \(cats * 25)%，狗系 \(100 - cats * 25)%"
      let matches = NSPredicate(format: "value CONTAINS %@", percentages)
      await fulfillment(of: [XCTNSPredicateExpectation(predicate: matches, object: card)], timeout: 10)
      openBottomEditor(in: app)
      for id in ["new-standard", "new-long"] {
        let button = app.buttons[id]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(button.isEnabled)
      }
      XCTAssertTrue(published.wait(for: \.isSelected, toEqual: true, timeout: 5))
      XCTAssertTrue(drafts.wait(for: \.isHittable, toEqual: true, timeout: 5))
      capture(camp)
      drafts.tap()
      XCTAssertTrue(drafts.wait(for: \.isSelected, toEqual: true, timeout: 5))
      capture(camp + "-drafts")
      published.tap()
      XCTAssertTrue(published.wait(for: \.isSelected, toEqual: true, timeout: 5))
    }

    // The app icon belongs to the installation. Exercise it only on the
    // explicitly designated disposable simulator, then restore the primary.
    if ProcessInfo.processInfo.environment["CATS_DOGS_ICON_QA"] == "1" {
      primaryTab("我", in: app).tap()
      let settings = app.buttons["open-settings"]
      for _ in 0..<5 where !settings.isHittable { app.swipeUp() }
      settings.tap()
      let toggle = app.switches["settings-interest-icon"].firstMatch
      XCTAssertTrue(toggle.waitForExistence(timeout: 6))
      @MainActor func acknowledgeIconChange(_ state: String) {
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let external = system.alerts.firstMatch
        let alert = external.waitForExistence(timeout: 8) ? external : app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 2))
        let confirmation = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        confirmation.name = "interest-icon-" + state
        confirmation.lifetime = .keepAlways
        add(confirmation)
        alert.buttons.firstMatch.tap()
      }
      @MainActor func toggleIcon() {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
      }
      capture("icon-before")
      toggleIcon()
      acknowledgeIconChange("dog")
      XCTAssertEqual(toggle.value as? String, "1")
      capture("icon-on")
      XCUIDevice.shared.press(.home)
      if app.state == .runningForeground {
        // Home can leave an expanded simulator in the foreground. Bring up
        // Settings without changing any setting to force a real scene change.
        XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate()
      } else {
        try await Task.sleep(for: .seconds(1))
        let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screen.name = "interest-system-icon"
        screen.lifetime = .keepAlways
        add(screen)
      }
      XCTAssertTrue([.runningBackground, .runningBackgroundSuspended].contains(app.state))
      // A new camp while the app is suspended must update the icon on return
      // without touching the switch or selecting a camp in the app.
      for path in targets {
        _ = try await call(path + "/reaction", "PUT", ["value": 1], token: reader)
      }
      let updated = try await call("me", "GET", token: reader)
      XCTAssertEqual((updated["petAffinity"] as? [String: Any])?["camp"] as? String, "cat")
      app.activate()
      acknowledgeIconChange("auto-cat")
      XCTAssertTrue(toggle.wait(for: \.isHittable, toEqual: true, timeout: 8))
      XCTAssertEqual(toggle.value as? String, "1")
      capture("icon-auto-cat")
      toggleIcon()
      acknowledgeIconChange("restored")
      XCTAssertEqual(toggle.value as? String, "0")
      capture("icon-restored")
    }
  }
}
#endif
