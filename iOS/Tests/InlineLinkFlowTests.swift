import XCTest

extension MobileFlowTests {
  #if targetEnvironment(simulator)
  @MainActor func testInlineBrowserAndLinkCorrection() async throws {
    try XCTSkipUnless(endpoint.host == "127.0.0.1" &&
                      ProcessInfo.processInfo.environment["CATS_DOGS_LINK_QA"] == "1")
    continueAfterFailure = false
    let id = UUID().uuidString.prefix(7).lowercased()
    let email = "links-" + id + "@qa.example", password = "River-" + id + "!"
    let person = try await call("auth/register","POST",[
      "name":"星河" + id, "email":email, "password":password, "deviceClass":peerDeviceClass])
    let key = try XCTUnwrap(person["token"] as? String)
    addTeardownBlock { [self] in _ = try await call("me","DELETE",["password":password],token:key) }
    _ = try await call("me","PATCH",["name":"星河" + id, "bio":"https://profile.invalid"],token:key)
    _ = try await createFixturePost(["requestId":UUID().uuidString, "text":"https://photos.invalid",
                                     "visibility":"public"], token:key)
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
    app.launch()
    try await profileLogin(app,email:email,password:password)
    func checkPage(_ host: String) {
      let text = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@", "https://" + host)).firstMatch
      XCTAssertTrue(text.waitForExistence(timeout:6))
      text.coordinate(withNormalizedOffset: CGVector(dx:0.20,dy:0.5)).tap()
      let copy = app.buttons["browser-copy"]
      XCTAssertTrue(copy.waitForExistence(timeout:6))
      XCTAssertTrue(app.buttons["browser-external"].isHittable)
      copy.tap()
      XCTAssertTrue(app.navigationBars[host].exists)
      app.buttons["完成"].firstMatch.tap()
    }
    checkPage("photos.invalid")
    primaryTab("我",in:app).tap()
    checkPage("profile.invalid")
    openBottomEditor(in:app)
    app.buttons["new-standard"].tap()
    let editor = app.textViews["compose-text"]
    XCTAssertTrue(editor.waitForExistence(timeout:6))
    editor.tap()
    editor.typeText("cats.org cats.org")
    let second = app.buttons["edit-detected-link-9"]
    XCTAssertTrue(second.waitForExistence(timeout:5))
    second.tap()
    let field = app.descendants(matching:.any)["correct-url"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout:5))
    XCTAssertEqual(field.value as? String, "cats.org")
    app.buttons["clear-url"].tap()
    field.typeText("cats.org/cats")
    let before = XCTAttachment(screenshot:app.screenshot())
    before.name = "correct-url"
    before.lifetime = .keepAlways
    add(before)
    XCTAssertEqual(field.value as? String, "cats.org/cats")
    XCTAssertTrue(app.buttons["apply-link"].isEnabled)
    app.buttons["apply-link"].tap()
    XCTAssertTrue(field.waitForNonExistence(timeout: 3))
    let after = XCTAttachment(screenshot:app.screenshot())
    after.name = "corrected"
    after.lifetime = .keepAlways
    add(after)
    XCTAssertTrue(editor.waitForExistence(timeout:4))
    XCTAssertEqual(editor.value as? String, "cats.org cats.org/cats")
    app.buttons["关闭"].tap()
    app.segmentedControls.buttons.matching(NSPredicate(format:"label BEGINSWITH %@", "草稿")).firstMatch.tap()
    let row = app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "draft-")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout:6))
    row.tap()
    XCTAssertTrue(editor.waitForExistence(timeout:6))
    XCTAssertEqual(editor.value as? String, "cats.org cats.org/cats")
  }
  #endif
}
