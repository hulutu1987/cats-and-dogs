import XCTest

extension MobileFlowTests {
  // Writes only to an explicitly enabled disposable simulator with Photos add-only access.
  #if targetEnvironment(simulator)
  @MainActor private func galleryPair() async throws -> (reader: String, author: String, email: String, password: String) {
    try XCTSkipUnless(hasFixtureReviewer && endpoint.host == "127.0.0.1" &&
                      ProcessInfo.processInfo.environment["CATS_DOGS_MEDIA_DOWNLOAD_QA"] == "1")
    continueAfterFailure = false
    let suffix = String(UUID().uuidString.prefix(8)).lowercased()
    let password = "Coast-" + suffix + "!"
    let email = "viewer-" + suffix + "@gallery.example"
    func account(_ address: String, _ name: String) async throws -> String {
      let result = try await call("auth/register", "POST", [
        "name": name, "email": address, "password": password, "deviceClass": peerDeviceClass])
      let token = try XCTUnwrap(result["token"] as? String)
      addTeardownBlock { [self] in _ = try await call("me", "DELETE", ["password": password], token: token) }
      return token
    }
    let reader = try await account(email, "一颗椰子")
    let author = try await account("other-" + email, "橘子汽水")
    return (reader, author, email, password)
  }

  @MainActor private func startGallery(_ email: String, _ password: String) async throws -> XCUIApplication {
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    try await profileLogin(app, email: email, password: password)
    return app
  }

  @MainActor func testWeChatOpensSystemSharePanel() async throws {
    let (_, author, email, password) = try await galleryPair()
    let post = try await createFixturePost([
      "requestId": UUID().uuidString, "text": "沿海岸散步", "visibility": "public",
      "imageBase64": try coastFixture()], token: author)
    let id = try XCTUnwrap(post["id"] as? String)
    try await awaitPublished(id, author: author)
    let app = try await startGallery(email, password)
    let share = app.buttons["share-post-" + id].firstMatch
    XCTAssertTrue(share.waitForExistence(timeout: 8))
    share.tap()
    let wechat = app.buttons["share-wechat"].firstMatch
    XCTAssertTrue(wechat.waitForExistence(timeout: 8))
    XCTAssertEqual(wechat.label, "分享到微信")
    if !wechat.isHittable { app.swipeUp() }
    let guide = app.staticTexts["wechat-share-guide"].firstMatch
    XCTAssertTrue(guide.waitForExistence(timeout: 10))
    XCTAssertEqual(guide.label, "在系统面板选择微信或 WeChat。若未显示，可复制链接后在微信粘贴。")
    let preview = XCTAttachment(screenshot: app.screenshot())
    preview.name = "wechat-share-guide"
    preview.lifetime = .keepAlways
    add(preview)
    wechat.tap()

    // The simulator need not have WeChat. Stop before choosing any recipient or action.
    let systemCopy = app.descendants(matching: .any).matching(
      NSPredicate(format: "label IN %@", ["拷贝", "Copy", "拷贝链接", "Copy Link"])).firstMatch
    XCTAssertTrue(systemCopy.waitForExistence(timeout: 8))
    let manual = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "复制链接并打开微信")).firstMatch
    XCTAssertTrue(manual.waitForExistence(timeout: 5))
    let panel = XCTAttachment(screenshot: app.screenshot())
    panel.name = "wechat-share-panel"
    panel.lifetime = .keepAlways
    add(panel)
  }

  @MainActor func testGalleryDownloadAndPublicSharePreview() async throws {
    let (reader, author, email, password) = try await galleryPair()
    func publish(_ token: String, _ caption: String) async throws -> String {
      let response = try await createFixturePost([
        "requestId": UUID().uuidString, "text": caption, "visibility": "public",
        "imageBase64": try coastFixture()], token: token)
      let id = try XCTUnwrap(response["id"] as? String)
      try await awaitPublished(id, author: token)
      return id
    }
    let own = try await publish(reader, "沿海岸散步")
    let other = try await publish(author, "海岸写生：浅滩上的一抹晴蓝。")
    let app = try await startGallery(email, password)

    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func download(_ isOwner: Bool) {
      let photo = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'open-photo-'")).firstMatch
      XCTAssertTrue(photo.waitForExistence(timeout: 8))
      photo.tap()
      let full = app.descendants(matching: .any).matching(
        NSPredicate(format: "identifier BEGINSWITH 'full-photo-'")).firstMatch
      XCTAssertTrue(full.waitForExistence(timeout: 8))
      full.press(forDuration: 0.75)
      let credited = app.buttons["下载图片（带水印）"].firstMatch
      let original = app.buttons["下载原图（无水印）"].firstMatch
      XCTAssertTrue(credited.waitForExistence(timeout: 5))
      XCTAssertEqual(original.exists, isOwner)
      capture(isOwner ? "owner-download" : "reader-download")
      (isOwner ? original : credited).tap()
      XCTAssertTrue(app.staticTexts["已保存到相册"].waitForExistence(timeout: 8))
      app.buttons["完成"].firstMatch.tap()
    }
    XCTAssertTrue(app.buttons["post-" + other].waitForExistence(timeout: 8))
    download(false)
    let share = app.buttons["share-post-" + other]
    XCTAssertTrue(share.waitForExistence(timeout: 5))
    share.tap()
    XCTAssertTrue(app.descendants(matching: .any)["post-share-preview"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.staticTexts["获得链接的人无需登录即可查看这条公开贴文。"].exists)
    XCTAssertTrue(app.buttons["copy-post-link"].exists)
    XCTAssertTrue(app.buttons["share-card"].exists)
    XCTAssertTrue(app.switches["share-with-link"].exists)
    for channel in ["x", "weibo", "wechat", "messages"] {
      XCTAssertTrue(app.buttons["share-" + channel].exists)
    }
    capture("share-preview")
    if !app.buttons["copy-post-link"].isHittable { app.swipeUp() }
    app.buttons["copy-post-link"].tap()
    let copied = app.buttons.matching(NSPredicate(format: "label == '链接已复制'")).firstMatch
    XCTAssertTrue(copied.waitForExistence(timeout: 8))
    capture("share-copied")
    app.buttons["关闭"].firstMatch.tap()
    let mine = app.buttons["post-" + own]
    if !mine.isHittable { app.swipeUp() }
    XCTAssertTrue(mine.waitForExistence(timeout: 8))
    mine.tap()
    XCTAssertTrue(app.navigationBars["帖子详情"].waitForExistence(timeout: 5))
    download(true)
    app.buttons["share-post-" + own].firstMatch.tap()
    let activity = app.buttons["share-card"].firstMatch
    XCTAssertTrue(activity.waitForExistence(timeout: 8))
    if ProcessInfo.processInfo.environment["CATS_DOGS_CARD_ONLY_QA"] == "1" {
      let toggle = app.switches["share-with-link"].firstMatch
      toggle.coordinate(withNormalizedOffset: CGVector(dx:0.93,dy:0.5)).tap()
      XCTAssertEqual(toggle.value as? String, "0")
      XCTAssertFalse(app.buttons["share-wechat"].exists)
      XCTAssertFalse(app.buttons["copy-post-link"].exists)
    }
    activity.tap()
    let systemCopy = app.descendants(matching: .any).matching(
      NSPredicate(format: "label IN %@", ["拷贝", "Copy", "存储图像", "Save Image", "Save to Files", "存储到文件"])
    ).firstMatch
    XCTAssertTrue(systemCopy.waitForExistence(timeout: 8))
    capture("share-activity")
  }

  @MainActor func testVideoDownloadRequiresOriginalAuthor() async throws {
    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let video = docs.appendingPathComponent("community-fixtures/coast.mp4")
    try XCTSkipUnless(FileManager.default.fileExists(atPath: video.path), "需要社区测试用短片。")
    let (reader, author, email, password) = try await galleryPair()
    func publish(_ token: String) async throws -> String {
      let response = try await createFixturePost([
        "requestId": UUID().uuidString, "text": "海岸 · 短片", "visibility": "public",
        "videoBase64": try Data(contentsOf: video).base64EncodedString()], token: token)
      let id = try XCTUnwrap(response["id"] as? String)
      try await awaitPublished(id, author: token)
      return id
    }
    let own = try await publish(reader)
    let other = try await publish(author)
    let app = try await startGallery(email, password)
    for post in [other, own] {
      let detail = app.buttons["post-" + post]
      XCTAssertTrue(detail.waitForExistence(timeout: 8))
      if !detail.isHittable { app.swipeUp() }
      detail.tap()
      let play = app.buttons["play-video"].firstMatch
      XCTAssertTrue(play.waitForExistence(timeout: 8))
      play.tap()
      XCTAssertTrue(app.buttons["video-player"].firstMatch.waitForExistence(timeout: 5))
      let save = app.buttons["download-video"].firstMatch
      XCTAssertEqual(save.exists, post == own)
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = post == own ? "owner-video" : "reader-video"
      shot.lifetime = .keepAlways
      add(shot)
      if post == own {
        save.tap()
        XCTAssertTrue(app.staticTexts["已保存到相册"].waitForExistence(timeout: 8))
      }
      navigateBack(in: app)
    }
  }
  #endif
}
