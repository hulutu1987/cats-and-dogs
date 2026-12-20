import UIKit
import XCTest

extension MobileFlowTests {
  @MainActor func testTimelineDesign() async throws {
    continueAfterFailure = false
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["CATS_DOGS_DESIGN_QA"] == "1", "通过专用 QA 环境运行截图。")
    let documents = try XCTUnwrap(
      FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
    let path = documents.appendingPathComponent("timeline-fixture.json")
    try XCTSkipUnless(FileManager.default.fileExists(atPath: path.path), "此用例需要隔离的时间线视觉测试账号。")
    let account = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: String])
    let email = try XCTUnwrap(account["email"])
    let password = try XCTUnwrap(account["password"])
    let phoneAuth = try await call(
      "auth/login", "POST", ["email": email, "password": password, "deviceClass": UIDevice.current.userInterfaceIdiom == .pad ? "tablet" : "phone"])
    _ = try await call(
      "auth/logout", "POST", [:], token: try XCTUnwrap(phoneAuth["token"] as? String))
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    let name = app.textFields["auth-email"]
    XCTAssertTrue(name.waitForExistence(timeout: 8))
    name.tap()
    name.typeText(email)
    let pass = app.secureTextFields["auth-password"]
    pass.tap()
    pass.typeText(password)
    app.buttons["auth-submit"].tap()
    let featuredID = account["featuredPostId"] ?? "3"
    let card = app.buttons["post-" + featuredID]
    XCTAssertTrue(card.waitForExistence(timeout: 12))
    // Reopen the signed-in session. System Passwords can otherwise cover the timeline during visual capture.
    app.terminate()
    app.launch()
    XCTAssertTrue(card.waitForExistence(timeout: 12))
    try await Task.sleep(for: .milliseconds(600))
    let brand = app.descendants(matching: .any)["timeline-brand"].firstMatch
    XCTAssertTrue(brand.waitForExistence(timeout: 5))
    XCTAssertEqual(brand.label, "cats&dogs")
    XCTAssertGreaterThan(brand.frame.width, 100, "首页字标被工具栏压缩")
    XCTAssertTrue(primaryTab("首页", in: app).isSelected)
    captureDesign(app, "feed")
    if ProcessInfo.processInfo.environment["CATS_DOGS_STORE_SCREENSHOTS"] == "1" {
      let tab = primaryTab("热榜", in: app)
      XCTAssertTrue(tab.isHittable)
      tab.tap()
      let topic = try XCTUnwrap(account["visibleTopic"])
      XCTAssertTrue(app.buttons["trend-" + topic].waitForExistence(timeout: 8))
      XCTAssertTrue(tab.isSelected)
      try await Task.sleep(for: .milliseconds(400))
      captureDesign(app, "trends")
      XCTAssertTrue(primaryTab("首页", in: app).isHittable)
      return
    }
    if ProcessInfo.processInfo.environment["CATS_DOGS_DESIGN_FEED_ONLY"] == "1" { return }
    app.buttons["repost-" + featuredID].tap()
    XCTAssertTrue(app.buttons["确认转发"].waitForExistence(timeout: 4))
    app.buttons["取消"].tap()
    card.tap()
    XCTAssertTrue(app.navigationBars["帖子详情"].waitForExistence(timeout: 5))
    let image = app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "open-photo-")).firstMatch
    XCTAssertTrue(image.waitForExistence(timeout: 5))
    captureDesign(app, "detail")
    navigateBack(in: app)
    app.buttons["reply-" + featuredID].tap()
    XCTAssertTrue(app.descendants(matching: .any)["comment-text"].firstMatch.waitForExistence(timeout: 5))
    navigateBack(in: app)
    app.buttons["author-for-post-" + featuredID].tap()
    XCTAssertTrue(app.descendants(matching: .any)["profile-score"].waitForExistence(timeout: 6))
    captureDesign(app, "profile")
    navigateBack(in: app)
    app.buttons["new-post"].tap()
    XCTAssertTrue(app.buttons["compose-submit"].waitForExistence(timeout: 5))
    captureDesign(app, "compose")
    app.buttons["关闭"].tap()
    app.buttons["互动通知"].tap()
    XCTAssertTrue(app.navigationBars["互动通知"].waitForExistence(timeout: 5))
    captureDesign(app, "inbox")
    primaryTab("我", in: app).tap()
    XCTAssertTrue(app.buttons["connections-following"].waitForExistence(timeout: 5))
    captureDesign(app, "me")
    app.buttons["connections-following"].tap()
    XCTAssertTrue(app.navigationBars["我的关注"].waitForExistence(timeout: 5))
    captureDesign(app, "following")
  }
  @MainActor private func captureDesign(_ app: XCUIApplication, _ name: String) {
    let image = XCTAttachment(screenshot: app.screenshot())
    image.name = "catsdogs-design-" + name
    image.lifetime = .keepAlways
    add(image)
  }
}
