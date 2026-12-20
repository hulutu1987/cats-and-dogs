import UIKit
import XCTest

extension MobileFlowTests {
  #if targetEnvironment(simulator)
  // Only against a disposable loopback database, with the bundled coast illustration
  // added to an isolated simulator's photo library before running the album test.
  @MainActor private func avatarApp() throws -> XCUIApplication {
    try XCTSkipUnless(endpoint.host == "127.0.0.1" && hasFixtureReviewer)
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    return app
  }

  @MainActor private func avatarShot(_ app: XCUIApplication, _ name: String) {
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "avatar-" + name
    shot.lifetime = .keepAlways
    add(shot)
  }

  @MainActor func testAvatarRegistrationProfileEditingAndDirectReset() async throws {
    let app = try avatarApp()
    let suffix = String(UUID().uuidString.prefix(8))
    let email = "preset-" + suffix + "@gallery.example", password = "Avi-" + suffix + "!"
    let registration = app.buttons["注册"]
    XCTAssertTrue(registration.waitForExistence(timeout: 10))
    registration.tap()
    let choose = app.buttons["register-avatar"]
    XCTAssertTrue(choose.waitForExistence(timeout: 5))
    choose.tap()
    let select = app.buttons["avatar-confirm"]
    XCTAssertTrue(select.waitForExistence(timeout: 5))
    XCTAssertFalse(select.isEnabled)
    avatarShot(app, "cats")
    app.buttons["狗狗"].tap()
    let dog = app.buttons["avatar-dog_10"]
    XCTAssertTrue(dog.waitForExistence(timeout: 5))
    dog.tap()
    avatarShot(app, "dogs")
    select.tap()
    XCTAssertTrue(choose.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(choose.value as? String, "狗狗 10")
    avatarShot(app, "registration")
    let user = app.textFields["auth-email"]
    user.tap(); user.typeText(email)
    let name = app.textFields["auth-name"]
    name.tap(); name.typeText("Nova" + suffix)
    let pw = app.secureTextFields["auth-password"]
    pw.tap(); pw.typeText(password + "\n")
    let agree = app.switches["accept-community-rules"]
    for _ in 0..<3 where !agree.isHittable { app.swipeUp() }
    agree.tap()
    let submit = app.buttons["auth-submit"]
    for _ in 0..<3 where !submit.isHittable { app.swipeUp() }
    submit.tap()
    let recovery = app.buttons["我已保存"]
    XCTAssertTrue(recovery.waitForExistence(timeout: 10))
    let decline = NSPredicate(format: "label IN %@", ["以后", "稍后", "Not Now"])
    let prompt = app.buttons.matching(decline).firstMatch
    let system = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons.matching(decline).firstMatch
    _ = prompt.waitForExistence(timeout: 2)
    for _ in 0..<3 where recovery.exists {
      if system.exists { system.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
      else if prompt.exists { prompt.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
      else { recovery.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
      try await Task.sleep(for: .milliseconds(600))
    }
    XCTAssertTrue(recovery.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["new-post"].waitForExistence(timeout: 10))
    primaryTab("我", in: app).tap()
    let me = app.buttons["me-avatar"]
    XCTAssertTrue(me.waitForExistence(timeout: 8))
    XCTAssertEqual(me.value as? String, "狗狗 10")
    let session = try await call("auth/login", "POST", ["email":email,"password":password,"deviceClass":peerDeviceClass])
    let token = try XCTUnwrap(session["token"] as? String)
    addTeardownBlock { [self] in _ = try await call("me", "DELETE", ["password": password], token: token) }
    let created = try await call("me", "GET", token: token)
    XCTAssertEqual(created["avatar"] as? String, "dog_10")

    app.buttons["编辑个人资料"].tap()
    let edit = app.buttons["profile-avatar"]
    XCTAssertTrue(edit.waitForExistence(timeout: 5)); edit.tap()
    app.buttons["猫猫"].tap()
    app.buttons["avatar-cat_03"].tap()
    select.tap()
    let save = app.buttons["save-profile"]
    XCTAssertTrue(save.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue(save.isEnabled)
    avatarShot(app, "editing")
    save.tap()
    XCTAssertTrue(me.waitForExistence(timeout: 8))
    XCTAssertEqual(me.value as? String, "猫猫 3")
    let changed = try await call("me", "GET", token: token)
    XCTAssertEqual(changed["avatar"] as? String, "cat_03")
    app.terminate()
    app.launch()
    XCTAssertTrue(app.buttons["new-post"].waitForExistence(timeout: 10))
    primaryTab("我", in: app).tap()
    XCTAssertTrue(me.waitForExistence(timeout: 8))
    XCTAssertEqual(me.value as? String, "猫猫 3")
    me.tap()
    app.buttons["avatar-cat_01"].tap()
    app.buttons["avatar-cancel"].tap()
    XCTAssertTrue(me.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(me.value as? String, "猫猫 3")
    me.tap()
    app.buttons["avatar-reset"].tap()
    select.tap()
    XCTAssertTrue(me.wait(for: \.isHittable, toEqual: true, timeout: 8))
    let cleared = try await call("me", "GET", token: token)
    XCTAssertEqual(cleared["avatar"] as? String ?? "", "")
  }

  @MainActor func testOwnAvatarPickerCropAndUpload() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["CATS_DOGS_AVATAR_ALBUM_QA"] == "1")
    let app = try avatarApp()
    let suffix = String(UUID().uuidString.prefix(8))
    let email = "avatar-" + suffix + "@gallery.example", password = "Art-" + suffix + "!"
    let acct = try await call("auth/register", "POST", [
      "email":email,"password":password,"name":"Reef" + suffix,"deviceClass":peerDeviceClass])
    let token = try XCTUnwrap(acct["token"] as? String)
    addTeardownBlock { [self] in _ = try await call("me", "DELETE", ["password": password], token: token) }
    try await profileLogin(app, email: email, password: password)
    primaryTab("我", in: app).tap()
    let me = app.buttons["me-avatar"]
    XCTAssertTrue(me.waitForExistence(timeout: 8))
    me.tap()
    let album = app.buttons["avatar-album"]
    XCTAssertTrue(album.waitForExistence(timeout: 5)); album.tap()
    let item = app.images.matching(NSPredicate(format: "label BEGINSWITH '照片' OR label BEGINSWITH 'Photo'")).firstMatch
    XCTAssertTrue(item.waitForExistence(timeout: 8))
    let point = item.frame
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.midX, dy: point.midY)).tap()
    let apply = app.buttons["crop-avatar-apply"]
    XCTAssertTrue(apply.waitForExistence(timeout: 7))
    let zoom = app.sliders["avatar-zoom"]
    zoom.adjust(toNormalizedSliderPosition: 0.4)
    let frame = app.descendants(matching: .any)["avatar-frame"].firstMatch
    let start = frame.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let end = frame.coordinate(withNormalizedOffset: CGVector(dx: 0.64, dy: 0.55))
    start.press(forDuration: 0.15, thenDragTo: end)
    avatarShot(app, "crop")
    let rotate = app.buttons["avatar-rotate"]
    rotate.tap()
    XCTAssertTrue(apply.waitForExistence(timeout: 5))
    avatarShot(app, "rotated")
    app.buttons["avatar-crop-reset"].tap()
    zoom.adjust(toNormalizedSliderPosition: 0.2)
    start.press(forDuration: 0.15, thenDragTo: end)
    apply.tap()
    let confirm = app.buttons["avatar-confirm"]
    XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 6))
    avatarShot(app, "review")
    confirm.tap()
    XCTAssertTrue(me.wait(for: \.isHittable, toEqual: true, timeout: 8))
    XCTAssertEqual(me.value as? String, "自定义照片")
    avatarShot(app, "uploaded")
    let saved = try await call("me", "GET", token: token)
    let photo = try XCTUnwrap(saved["avatar"] as? String)
    XCTAssertTrue(photo.hasPrefix("jpeg:"))
    XCTAssertLessThanOrEqual(photo.count, 65_541)
    let image = try XCTUnwrap(UIImage(data: XCTUnwrap(Data(base64Encoded: String(photo.dropFirst(5))))))
    XCTAssertEqual(image.cgImage?.width, 256)
    XCTAssertEqual(image.cgImage?.height, 256)
    me.tap()
    app.buttons["avatar-recrop"].tap()
    XCTAssertTrue(apply.waitForExistence(timeout: 5))
    app.buttons["crop-avatar-cancel"].tap()
    app.buttons["avatar-cancel"].tap()
    let retained = try await call("me", "GET", token: token)
    XCTAssertTrue(retained["avatar"] as? String == photo)
  }
  #endif
}
