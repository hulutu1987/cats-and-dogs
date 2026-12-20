import XCTest

extension MobileFlowTests {
  @MainActor private func startOriginSession(_ scenarios: [String]) async throws
    -> (app: XCUIApplication, token: String, run: String, scenario: String)
  {
    let scenario = ProcessInfo.processInfo.environment["CATS_DOGS_ORIGIN_SCENARIO"] ?? ""
    try XCTSkipUnless(scenarios.contains(scenario) && endpoint.host == "127.0.0.1",
                      "使用隔离联调服务和模拟器预设的位置权限。")
    continueAfterFailure = false
    let run = String(UUID().uuidString.prefix(8))
    let email = "origin-\(run)@catsdogs.example", password = "Qa-\(run)-A1"
    let account = try await call("auth/register", "POST", [
      "name": "发帖验收", "email": email, "password": password, "deviceClass": peerDeviceClass,
    ])
    let token = try XCTUnwrap(account["token"] as? String)
    addTeardownBlock { [self] in
      _ = try await call("me", "DELETE", ["password": password], token: token)
    }

    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    let emailField = app.textFields["auth-email"]
    XCTAssertTrue(emailField.waitForExistence(timeout: 15))
    emailField.tap(); emailField.typeText(email)
    let pw = app.secureTextFields["auth-password"]
    pw.tap(); pw.typeText(password + "\n")
    openOriginDraft(in: app)
    XCTAssertEqual(app.switches["origin-auto"].value as? String, "0")
    return (app, token, run, scenario)
  }

  @MainActor private func openOriginDraft(in app: XCUIApplication) {
    openBottomEditor(in: app)
    app.buttons["new-standard"].tap()
    XCTAssertTrue(app.switches["origin-auto"].waitForExistence(timeout: 6))
  }

  @MainActor private func captureOrigin(_ app: XCUIApplication, _ name: String) {
    let image = XCTAttachment(screenshot: app.screenshot())
    image.name = "origin-" + name
    image.lifetime = .keepAlways
    add(image)
  }

  @MainActor private func visibleOrigin(in app: XCUIApplication) throws -> String {
    // The editor sheet can leave published rows in the underlying accessibility tree.
    let visible = app.staticTexts.matching(identifier: "post-origin").allElementsBoundByIndex.filter { $0.isHittable }
    XCTAssertEqual(visible.count, 1)
    return try XCTUnwrap(visible.first).label
  }

  @MainActor private func resolvedCity(in app: XCUIApplication) throws -> String {
    let remove = app.buttons["origin-remove"]
    XCTAssertTrue(remove.waitForExistence(timeout: 23),
                  app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " "))
    let parts = try visibleOrigin(in: app).components(separatedBy: " · ")
    XCTAssertEqual(parts.count, 2)
    let city = try XCTUnwrap(parts.last)
    XCTAssertFalse(city.isEmpty)
    return city
  }

  @MainActor private func typeOriginTitle(_ title: String, in app: XCUIApplication) {
    let editor = app.textViews["compose-text"]
    XCTAssertTrue(editor.waitForExistence(timeout: 5))
    editor.tap()
    editor.typeText(title)
  }

  @MainActor private func publishAndVerifyOrigin(in app: XCUIApplication, title: String, token: String,
                                                 city: String?, evidence: String) async throws {
    let submit = app.buttons["compose-submit"]
    XCTAssertTrue(submit.isEnabled)
    submit.tap()
    let home = primaryTab("首页", in: app)
    XCTAssertTrue(home.wait(for: \.isHittable, toEqual: true, timeout: 15))
    home.tap()
    let row = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH 'post-' AND label CONTAINS %@", title)).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 15))

    // Compare the displayed minute with the committed timestamp, including minute-boundary uploads.
    let page = try await call("posts", "GET", token: token)
    let post = try XCTUnwrap((page["items"] as? [[String: Any]])?.first(where: { $0["text"] as? String == title }))
    XCTAssertEqual(row.identifier, "post-" + (try XCTUnwrap(post["id"] as? String)))
    let model = try XCTUnwrap(post["deviceModel"] as? String)
    XCTAssertTrue(model.hasPrefix("iPhone") || model.hasPrefix("iPad"))
    XCTAssertEqual(post["locationCity"] as? String, city)
    let seconds = try XCTUnwrap(post["createdAt"] as? NSNumber).doubleValue
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = .current
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    let minute = formatter.string(from: Date(timeIntervalSince1970: seconds))
    let expected = [model, city, minute].compactMap { $0 }.joined(separator: " · ")
    XCTAssertTrue(row.label.contains(expected), "首页缺少完整来源信息。实际内容为 \(row.label)")
    captureOrigin(app, evidence + "-feed")
    row.tap()
    let line = app.staticTexts["post-origin"]
    XCTAssertTrue(line.waitForExistence(timeout: 8))
    XCTAssertEqual(line.label, expected)
    captureOrigin(app, evidence)
  }

  @MainActor func testPostShowsDeviceAndSelectedCity() async throws {
    let (app, token, run, scenario) = try await startOriginSession(["granted", "denied"])
    let addCity = app.buttons["origin-add"], removeCity = app.buttons["origin-remove"]
    XCTAssertTrue(addCity.waitForExistence(timeout: 5))
    addCity.tap()
    var expectedCity: String?
    if scenario == "granted" {
      let firstCity = try resolvedCity(in: app)
      removeCity.tap()
      XCTAssertTrue(addCity.waitForExistence(timeout: 3))
      XCTAssertFalse(try visibleOrigin(in: app).contains(firstCity))
      addCity.tap()
      expectedCity = try resolvedCity(in: app)
      XCTAssertEqual(expectedCity, firstCity)
    } else {
      let denied = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "尚未获准定位")).firstMatch
      XCTAssertTrue(denied.waitForExistence(timeout: 8))
      XCTAssertFalse(removeCity.exists)
    }
    XCTAssertEqual(app.switches["origin-auto"].value as? String, "0")
    captureOrigin(app, scenario + "-editor")
    let title = "Origin check \(run)"
    typeOriginTitle(title, in: app)
    try await publishAndVerifyOrigin(in: app, title: title, token: token, city: expectedCity, evidence: scenario)
  }

  @MainActor func testDisablingAutomaticCityClearsReopenedDraft() async throws {
    let (app, _, run, _) = try await startOriginSession(["granted"])
    app.switches["origin-auto"].tap()
    let city = try resolvedCity(in: app)
    let title = "Saved draft \(run)"
    typeOriginTitle(title, in: app)
    app.buttons["关闭"].tap()
    let myTab = primaryTab("我", in: app)
    XCTAssertTrue(myTab.wait(for: \.isHittable, toEqual: true, timeout: 8))
    myTab.tap()
    let entry = app.buttons["open-settings"]
    for _ in 0..<5 where !entry.exists || !entry.isHittable { app.swipeUp() }
    XCTAssertTrue(entry.waitForExistence(timeout: 5))
    entry.tap()
    let automatic = app.switches["settings-auto-city"]
    XCTAssertTrue(automatic.waitForExistence(timeout: 6))
    XCTAssertEqual(automatic.value as? String, "1")
    // The List row includes the text and icon. Hit the actual switch at its trailing edge.
    automatic.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    XCTAssertEqual(automatic.value as? String, "0")
    captureOrigin(app, "settings-disabled")
    openBottomEditor(in: app)
    let drafts = app.segmentedControls.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "草稿")).firstMatch
    drafts.tap()
    let draft = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'draft-' AND label CONTAINS %@", title)).firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout: 5))
    draft.tap()
    XCTAssertTrue(app.buttons["origin-add"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.switches["origin-auto"].value as? String, "0")
    XCTAssertFalse(app.buttons["origin-remove"].exists)
    XCTAssertFalse(try visibleOrigin(in: app).contains(city))
    captureOrigin(app, "settings-reopened")
  }

  @MainActor func testAutomaticCityOnNewPostsAndSingleDraftOptOut() async throws {
    let (app, token, run, _) = try await startOriginSession(["granted"])
    let automatic = app.switches["origin-auto"]
    XCTAssertTrue(app.buttons["origin-add"].waitForExistence(timeout: 5))
    automatic.tap()
    let city = try resolvedCity(in: app)
    XCTAssertEqual(automatic.value as? String, "1")
    captureOrigin(app, "auto-enabled-editor")
    let first = "Auto city \(run)"
    typeOriginTitle(first, in: app)
    try await publishAndVerifyOrigin(in: app, title: first, token: token, city: city, evidence: "auto-first")

    // Reopen the same account. The new post must resolve its city without a single-use add tap.
    app.terminate()
    app.launch()
    openOriginDraft(in: app)
    XCTAssertEqual(automatic.value as? String, "1")
    XCTAssertEqual(try resolvedCity(in: app), city)
    captureOrigin(app, "auto-second-editor")
    app.buttons["origin-remove"].tap()
    XCTAssertTrue(app.buttons["origin-add"].waitForExistence(timeout: 4))
    XCTAssertEqual(automatic.value as? String, "1")
    let second = "Without city \(run)"
    typeOriginTitle(second, in: app)
    app.buttons["关闭"].tap()

    let drafts = app.segmentedControls.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "草稿")).firstMatch
    XCTAssertTrue(drafts.waitForExistence(timeout: 6))
    drafts.tap()
    let draft = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'draft-'")).firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout: 6))
    draft.tap()
    XCTAssertTrue(app.buttons["origin-add"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.textViews["compose-text"].value as? String, second)
    XCTAssertEqual(automatic.value as? String, "1")
    XCTAssertFalse(app.buttons["origin-remove"].exists)
    XCTAssertFalse(try visibleOrigin(in: app).contains(city))
    captureOrigin(app, "auto-opt-out-reopened")
    try await publishAndVerifyOrigin(in: app, title: second, token: token, city: nil, evidence: "auto-opt-out")
  }
}
