import XCTest

extension MobileFlowTests {
  @MainActor func testImageApplyNineMediaDragAndPostBoards() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["CATS_DOGS_EDITOR_QA"] == "1"
                      && endpoint.host == "127.0.0.1", "仅使用独立临时服务。")
    continueAfterFailure = false
    let suffix = UUID().uuidString.prefix(8).lowercased()
    let email = suffix + "@media.example"
    let password = "Camera-" + suffix + "!"
    let account = try await call("auth/register", "POST", ["name": "小澄" + String(suffix.prefix(4)),
      "email": email, "password": password, "deviceClass": peerDeviceClass])
    let token = try XCTUnwrap(account["token"] as? String)
    addTeardownBlock { [self] in _ = try await call("me", "DELETE", ["password": password], token: token) }
    func attachment(_ name: String) throws -> [String:String] {
      let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "art_" + name, withExtension: "png"))
      return ["kind":"image", "dataBase64":try Data(contentsOf: file).base64EncodedString()]
    }
    let files = try (0..<9).map { try attachment(["coast","rain","orchard"][$0 % 3]) }
    let story = try await createFixturePost(["kind":"long", "visibility":"public", "text":"沿海岸散步",
      "articleTitle":"海风从窗边经过", "articleLead":"早班渡轮上，一只小猫在等太阳升起。",
      "attachments":[files[0]], "requestId":UUID().uuidString], token:token)
    let storyID = try XCTUnwrap(story["id"] as? String)
    try await awaitPublished(storyID, author:token)
    let short = try await createFixturePost(["text":"猫咪散步日记。今天的晚霞是粉色的。","visibility":"public",
      "requestId":UUID().uuidString], token: token)
    let shortID = try XCTUnwrap(short["id"] as? String)
    let gallery = try await createFixturePost(["text":"窗边的九段时光","visibility":"private","layout":"grid9",
      "attachments":files, "requestId":UUID().uuidString], token:token)
    let galleryID = try XCTUnwrap(gallery["id"] as? String)
    let initial = try XCTUnwrap(gallery["attachments"] as? [[String:Any]]).compactMap { $0["id"] as? String }
    XCTAssertEqual(initial.count, 9)
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
    app.launch()
    func shot(_ label: String) {
      let snap = XCTAttachment(screenshot: app.screenshot())
      snap.name = "media-" + label
      snap.lifetime = .keepAlways
      add(snap)
    }
    func reveal(_ element: XCUIElement) {
      XCTAssertTrue(element.waitForExistence(timeout: 8))
      for _ in 0..<6 {
        let y = element.frame.midY
        if element.isHittable && y > 115 && y < app.frame.maxY-60 { return }
        if y > 0 && y < 115 { app.swipeDown() } else { app.swipeUp() }
      }
      XCTAssertTrue(element.isHittable)
    }
    let login = app.textFields["auth-email"]
    XCTAssertTrue(login.waitForExistence(timeout:15)); login.tap(); login.typeText(email)
    let pass = app.secureTextFields["auth-password"]; pass.tap(); pass.typeText(password + "\n")
    openBottomEditor(in: app)
    primaryTab("热榜", in:app).tap()
    let board = app.segmentedControls.buttons["短帖"]
    XCTAssertTrue(board.waitForExistence(timeout:8)); board.tap()
    XCTAssertTrue(app.buttons["trend-post-" + shortID].waitForExistence(timeout:8)); shot("short-board")
    app.segmentedControls.buttons["长文"].tap()
    let ranking = app.buttons["trend-post-" + storyID]
    XCTAssertTrue(ranking.waitForExistence(timeout:8)); shot("article-board"); ranking.tap()
    XCTAssertTrue(app.staticTexts["article-title"].waitForExistence(timeout:8))
    shot("article-detail")
    navigateBack(in:app)
    primaryTab("编辑", in:app).tap()
    let target = app.buttons["edit-post-" + galleryID]
    reveal(target); target.tap()
    let grid = app.buttons["editor-option-grid9"]
    reveal(grid)
    XCTAssertTrue(grid.isSelected)
    shot("grid9")
    for key in ["horizontal", "grid6", "grid4", "grid9"] {
      let mode = app.buttons["editor-option-" + key]; reveal(mode); mode.tap()
      XCTAssertTrue(mode.isSelected)
    }
    let first = app.buttons["edit-image-0"], second = app.buttons["edit-image-1"]
    reveal(first)
    first.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.64)).press(forDuration: 0.9,
      thenDragTo: second.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.6)),
      withVelocity: .slow, thenHoldForDuration: 0.5)
    shot("reordered")
    let third = app.buttons["edit-image-2"]; reveal(third)
    third.coordinate(withNormalizedOffset: CGVector(dx: 0.40, dy: 0.64)).tap()
    let rotate = app.buttons["rotate-photo"]
    XCTAssertTrue(rotate.waitForExistence(timeout: 12)); rotate.tap()
    let square = app.buttons["crop-1:1"]
    XCTAssertTrue(square.wait(for: \.isEnabled, toEqual: true, timeout: 6)); square.tap()
    app.buttons["mirror-photo"].tap()
    let apply = app.buttons["apply-photo"]
    XCTAssertTrue(apply.wait(for: \.isEnabled, toEqual: true, timeout: 6))
    shot("crop"); apply.tap()
    XCTAssertTrue(apply.waitForNonExistence(timeout: 12)); shot("applied")
    let preview = app.buttons["editor-preview"]; reveal(preview); preview.tap()
    let back = app.buttons["preview-done"]
    XCTAssertTrue(back.waitForExistence(timeout:6)); shot("preview"); back.tap()
    app.buttons["compose-submit"].tap()
    XCTAssertTrue(app.buttons["new-standard"].waitForExistence(timeout:14))
    let changed = try await call("posts/"+galleryID, "GET", token: token)
    let media = try XCTUnwrap(changed["attachments"] as? [[String:Any]])
    let ids = media.compactMap { $0["id"] as? String }
    XCTAssertEqual(ids.count,9)
    XCTAssertEqual(ids[0],initial[1]); XCTAssertEqual(ids[1],initial[0])
    XCTAssertNotEqual(ids[2],initial[2]); XCTAssertEqual(ids.dropFirst(3),initial.dropFirst(3))
    XCTAssertEqual(media[2]["width"] as? Int, media[2]["height"] as? Int)
  }
}
