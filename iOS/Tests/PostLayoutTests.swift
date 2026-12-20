import UIKit
import XCTest

extension MobileFlowTests {
  @MainActor func testThreePhotoArticleLayoutAndFullImage() async throws {
    continueAfterFailure = false
    let suffix = UUID().uuidString.prefix(8).lowercased()
    let email = suffix + "@article.example"
    let password = "Article-" + suffix
    let account = try await call("auth/register", "POST", [
      "email": email, "name": "风景手记", "password": password, "deviceClass": peerDeviceClass,
      "termsVersion": "2026-12-17.3", "privacyVersion": "2026-12-17.3",
    ])
    let token = try XCTUnwrap(account["token"] as? String)
    addTeardownBlock { [self] in _ = try await call("me", "DELETE", ["password": password], token: token) }
    let offer = try await call("posts/quote", "POST", ["kind":"standard"], token: token)
    XCTAssertEqual(offer["allowed"] as? Bool, true)
    let pictures = try ["art_coast","art_rain","art_orchard"].map { name in
      let resource = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension:"png"))
      return ["kind":"image", "dataBase64":try Data(contentsOf: resource).base64EncodedString()]
    }
    let post = try await call("posts", "POST", [
      "requestId": String(suffix), "kind":"standard", "visibility":"private",
      "layout":"grid", "placement":"before", "text":"## 沿海手记\n今天走过**三处浅滩**。",
      "attachments": pictures,
    ], token:token)
    let id = try XCTUnwrap(post["id"] as? String)
    let assets = try XCTUnwrap(post["attachments"] as? [[String:Any]])
    XCTAssertEqual(assets.count, 3)
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
    app.launch()
    let field = app.textFields["auth-email"]
    XCTAssertTrue(field.waitForExistence(timeout: 12))
    field.tap(); field.typeText(email)
    let pwd = app.secureTextFields["auth-password"]
    pwd.tap(); pwd.typeText(password)
    app.buttons["auth-submit"].tap()
    let card = app.buttons["post-" + id]
    XCTAssertTrue(card.waitForExistence(timeout: 12))
    let decline = NSPredicate(format:"label IN %@",["以后","稍后","Not Now"])
    let later = app.buttons.matching(decline).firstMatch
    let systemLater = XCUIApplication(bundleIdentifier:"com.apple.springboard").buttons.matching(decline).firstMatch
    if systemLater.waitForExistence(timeout:2) { systemLater.tap() }
    else if later.exists { later.tap() }
    card.tap()
    let detail = app.navigationBars["帖子详情"]
    if !detail.waitForExistence(timeout:3), card.isHittable { card.tap() }
    XCTAssertTrue(detail.waitForExistence(timeout:8))
    let buttons = try assets.map { app.buttons["open-photo-" + (try XCTUnwrap($0["id"] as? String))] }
    XCTAssertTrue(buttons[0].waitForExistence(timeout:10))
    let (a,b,c) = (buttons[0].frame,buttons[1].frame,buttons[2].frame)
    XCTAssertGreaterThan(a.size.width, 40)
    XCTAssertGreaterThan(a.height,b.height * 1.9)
    XCTAssertEqual(a.minY,b.minY,accuracy:2)
    XCTAssertEqual(b.minX,c.minX,accuracy:2)
    XCTAssertLessThan(a.maxX,b.minX)
    XCTAssertLessThan(b.maxY,c.minY)
    let title = app.staticTexts.containing(NSPredicate(format:"label CONTAINS %@", "沿海手记")).firstMatch
    XCTAssertTrue(title.exists)
    XCTAssertFalse(title.label.contains("**"))
    XCTAssertFalse(title.label.contains("##"))
    XCTAssertLessThan(a.maxY,title.frame.minY + 1)
    let photo = XCTAttachment(screenshot:app.screenshot()); photo.name = "three-photo-article"; photo.lifetime = .keepAlways; add(photo)
    buttons[1].tap()
    XCTAssertTrue(app.navigationBars["2 / 3"].waitForExistence(timeout:8))
    app.buttons["完成"].tap()
    XCTAssertTrue(buttons[0].waitForExistence(timeout:6))
  }
}
