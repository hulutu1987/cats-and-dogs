import XCTest

extension MobileFlowTests {
  @MainActor func testForegroundShowsPeerPostWithoutRefresh() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["CATS_DOGS_EDITOR_QA"] == "1"
                      && endpoint.host == "127.0.0.1", "使用隔离的本地服务。")
    continueAfterFailure = false
    let suffix = String(UUID().uuidString.prefix(8)).lowercased()
    let email = suffix + "@resume.example"
    let password = "Resume-" + suffix + "!"
    var keys = [String]()
    for prefix in ["", "peer"] {
      let result = try await call("auth/register", "POST", ["email":prefix + email, "password":password,
          "name":(prefix.isEmpty ? "松叶" : "果园") + String(suffix.prefix(5)), "deviceClass":peerDeviceClass])
      let key = try XCTUnwrap(result["token"] as? String)
      keys.append(key)
      addTeardownBlock { [self] in _ = try await call("me", "DELETE", ["password": password], token: key) }
    }
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
    app.launch()
    let login = app.textFields["auth-email"]
    XCTAssertTrue(login.waitForExistence(timeout:15))
    login.tap()
    login.typeText(email)
    let pass = app.secureTextFields["auth-password"]
    pass.tap()
    pass.typeText(password + "\n")
    openBottomEditor(in: app)
    primaryTab("首页", in:app).tap()
    for index in 1...3 {
      XCUIDevice.shared.press(.home)
      XCTAssertTrue(app.wait(for: .runningBackground, timeout: 6) || app.state == .runningBackgroundSuspended)
      let post = try await createFixturePost(["text":"第\(index)次回到前台", "visibility":"public",
        "requestId": UUID().uuidString], token:keys[1])
      let id = try XCTUnwrap(post["id"] as? String)
      app.activate()
      XCTAssertTrue(app.buttons["post-" + id].waitForExistence(timeout: 6))
    }
  }
}
