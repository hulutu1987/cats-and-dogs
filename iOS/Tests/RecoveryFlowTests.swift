import XCTest

extension MobileFlowTests {
  @MainActor
  private func recoveryClient(at url: URL) throws -> XCUIApplication {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["CATS_DOGS_RECOVERY_QA"] == "1"
                      && url.host == "127.0.0.1" && endpoint.host == "127.0.0.1",
                      "账号恢复测试仅使用独立的回环测试服务。")
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = url.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    XCTAssertTrue(app.textFields["auth-email"].waitForExistence(timeout: 15))
    return app
  }

  @MainActor
  func testUnavailableServiceLeavesLoginUsable() throws {
    continueAfterFailure = false
    let env = ProcessInfo.processInfo.environment
    guard let offline = env["CATS_DOGS_UNAVAILABLE_URL"].flatMap(URL.init(string:)) else {
      throw XCTSkip("需要一个未监听的本机回环地址。")
    }
    let app = try recoveryClient(at: offline)
    let email = app.textFields["auth-email"]
    email.tap()
    email.typeText("offline@fixture.example")
    let password = app.secureTextFields["auth-password"]
    password.tap()
    password.typeText("OfflineFixture9\n")
    let error = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "网络", "重试")).firstMatch
    XCTAssertTrue(error.waitForExistence(timeout: 17))
    XCTAssertTrue(app.buttons["auth-submit"].isEnabled)
    XCTAssertFalse(app.buttons["new-post"].exists)
    app.buttons["找回密码"].tap()
    XCTAssertFalse(app.buttons["auth-submit"].isEnabled)
    XCTAssertEqual(email.value as? String, "offline@fixture.example")
  }

  @MainActor
  func testRecoveryInvalidatesOldCredentialsAndSessions() async throws {
    continueAfterFailure = false
    let app = try recoveryClient(at: endpoint)
    let suffix = UUID().uuidString.prefix(10).lowercased()
    let email = "recover-" + suffix + "@fixture.example"
    let old = "Initial9-" + suffix
    let fresh = "Updated8-" + suffix
    let user = try await call("auth/register", "POST", [
      "name":"测试读者", "email":email, "password":old, "deviceClass":peerDeviceClass])
    let previous = try XCTUnwrap(user["token"] as? String)
    let code = try XCTUnwrap(user["recoveryCode"] as? String)
    let address = app.textFields["auth-email"]
    address.tap()
    address.typeText(email)
    let password = app.secureTextFields["auth-password"]
    password.tap()
    password.typeText("WrongInput8\n")
    let failure = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@", "邮箱或密码有误")).firstMatch
    XCTAssertTrue(failure.waitForExistence(timeout: 8))
    XCTAssertFalse(app.buttons["new-post"].exists)
    app.buttons["找回密码"].tap()
    let key = app.secureTextFields["auth-recovery-code"]
    XCTAssertTrue(key.waitForExistence(timeout: 5))
    key.tap()
    key.typeText(code)
    // Only inspect the masked length. A first-keystroke reset used to leave one character.
    XCTAssertEqual((key.value as? String)?.count, code.count)
    password.tap()
    password.typeText(fresh + "\n")
    let saved = app.buttons["我已保存"]
    XCTAssertTrue(saved.waitForExistence(timeout: 10))
    saved.tap()
    XCTAssertTrue(address.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["auth-submit"].isEnabled)

    func status(_ path: String, body: [String:String]? = nil, token: String? = nil) async throws -> Int {
      var request = URLRequest(url: endpoint.appendingPathComponent(path))
      if let body {
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      }
      if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
      let (_, response) = try await URLSession.shared.data(for: request)
      return try XCTUnwrap((response as? HTTPURLResponse)?.statusCode)
    }
    let stale = try await status("me", token: previous)
    let oldLogin = try await status("auth/login", body: ["email": email, "password": old])
    let replay = try await status("auth/reset", body: ["email": email, "password": old, "recoveryCode": code])
    XCTAssertEqual(stale, 401)
    XCTAssertEqual(oldLogin, 401)
    XCTAssertEqual(replay, 403)
    password.tap()
    password.typeText(fresh + "\n")
    XCTAssertTrue(app.buttons["new-post"].waitForExistence(timeout: 12))
    app.terminate()
    // Logging into another phone invalidates this phone's session at next launch.
    let replacement = try await call("auth/login", "POST", [
      "email":email, "password":fresh, "deviceClass":peerDeviceClass == "phone" ? "tablet" : "phone"])
    let replacementToken = try XCTUnwrap(replacement["token"] as? String)
    addTeardownBlock { [self] in
      _ = try await call("me", "DELETE", ["password":fresh], token:replacementToken)
    }
    app.launch()
    XCTAssertTrue(address.waitForExistence(timeout: 12))
    XCTAssertFalse(app.buttons["new-post"].exists)
  }
}
