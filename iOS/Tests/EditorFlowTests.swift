import XCTest

extension MobileFlowTests {
  @MainActor func openBottomEditor(in app: XCUIApplication) {
    if !app.buttons["bottom-tab-编辑"].exists && !app.tabBars.buttons["编辑"].exists {
      XCTAssertTrue(app.buttons["new-post"].waitForExistence(timeout:12))
    }
    let tab = primaryTab("编辑", in:app)
    XCTAssertTrue(tab.waitForExistence(timeout:10))
    let decline = NSPredicate(format: "label IN %@", ["以后","稍后","Not Now"])
    let system = XCUIApplication(bundleIdentifier:"com.apple.springboard").buttons.matching(decline).firstMatch
    let prompt = app.buttons.matching(decline).firstMatch
    func dismissPasswordPrompt() {
      if system.exists && system.isHittable { system.tap() }
      else if prompt.exists && prompt.isHittable { prompt.tap() }
    }
    _ = system.waitForExistence(timeout:1)
    let destination = app.buttons["new-standard"]
    for _ in 0..<3 where !destination.exists {
      dismissPasswordPrompt()
      tab.tap()
      _ = destination.waitForExistence(timeout:3)
    }
    // Passwords may appear after the tab transition while the underlying button already exists.
    dismissPasswordPrompt()
    XCTAssertTrue(destination.wait(for: \.isHittable, toEqual: true, timeout: 4))
    XCTAssertTrue(tab.isSelected)
  }

  @MainActor func testBottomEditorTabOrderAndDraftReturn() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["CATS_DOGS_EDITOR_QA"] == "1" && endpoint.host == "127.0.0.1",
                      "在独立本机编辑测试服务上运行。")
    continueAfterFailure = false
    let suffix = String(UUID().uuidString.prefix(8)), password = "Coast-" + suffix + "!"
    let email = "tabs-" + suffix + "@catsdogs.example"
    let account = try await call("auth/register","POST",["name":"岚岸","email":email,"password":password,"deviceClass":peerDeviceClass])
    let token = try XCTUnwrap(account["token"] as? String)
    addTeardownBlock { [self] in _ = try await call("me","DELETE",["password":password],token:token) }
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
    app.launch()
    let field = app.textFields["auth-email"]
    XCTAssertTrue(field.waitForExistence(timeout:12)); field.tap(); field.typeText(email)
    let pw = app.secureTextFields["auth-password"]; pw.tap(); pw.typeText(password + "\n")
    XCTAssertTrue(app.buttons["new-post"].waitForExistence(timeout:12))
    let home = primaryTab("首页", in:app)
    XCTAssertTrue(home.waitForExistence(timeout:12))
    openBottomEditor(in:app)
    let titles = ["首页","热榜","我","编辑"]
    let tabs = titles.map { primaryTab($0, in:app) }
    for button in tabs {
      XCTAssertTrue(button.isHittable)
      XCTAssertGreaterThan(button.frame.midY, app.frame.height * 0.75)
      XCTAssertEqual(button.frame.midY, tabs[0].frame.midY, accuracy:6)
    }
    for index in 1..<tabs.count { XCTAssertLessThan(tabs[index-1].frame.midX, tabs[index].frame.midX) }
    if app.buttons["bottom-tab-编辑"].exists {
      XCTAssertEqual(app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "bottom-tab-")).count, 4)
    } else {
      XCTAssertEqual(app.tabBars.buttons.count, 4)
    }
    let editor = app.textViews["compose-text"]
    let emptyDrafts = app.segmentedControls.buttons.matching(NSPredicate(format:"label == %@", "草稿（0）")).firstMatch
    XCTAssertTrue(emptyDrafts.exists)
    app.buttons["new-standard"].tap()
    XCTAssertTrue(editor.waitForExistence(timeout:5))
    editor.tap(); editor.typeText("Morning at the harbor")
    app.buttons["关闭"].tap()
    let drafts = app.segmentedControls.buttons.matching(NSPredicate(format:"label BEGINSWITH %@", "草稿")).firstMatch
    drafts.tap()
    let row = app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "draft-")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout:6))
    let screenshot = XCTAttachment(screenshot:app.screenshot()); screenshot.name = "editor-bottom-editor"
    screenshot.lifetime = .keepAlways; add(screenshot)
    tabs[1].tap(); XCTAssertTrue(tabs[1].isSelected)
    openBottomEditor(in:app); XCTAssertTrue(row.waitForExistence(timeout:5))
    tabs[2].tap(); XCTAssertTrue(tabs[2].isSelected)
    XCTAssertFalse(app.descendants(matching:.any)["profile-editor"].exists)
    XCTAssertTrue(app.buttons["主页分享链接"].exists)
    app.buttons["编辑个人资料"].tap()
    XCTAssertTrue(app.navigationBars["编辑资料"].waitForExistence(timeout:5))
    openBottomEditor(in:app); row.tap()
    XCTAssertTrue(editor.waitForExistence(timeout:5)); XCTAssertEqual(editor.value as? String, "Morning at the harbor")
    app.buttons["关闭"].tap()
    tabs[2].tap(); XCTAssertTrue(app.navigationBars["编辑资料"].waitForExistence(timeout:5))
    home.tap()
    let quick = app.buttons["new-post"]
    XCTAssertTrue(quick.waitForExistence(timeout:5))
    for tab in tabs { XCTAssertFalse(quick.frame.intersects(tab.frame), "首页发帖与底部标签重叠") }
    quick.tap()
    XCTAssertTrue(editor.waitForExistence(timeout:5)); XCTAssertEqual(editor.value as? String, "Morning at the harbor")
    app.buttons["关闭"].tap()
    openBottomEditor(in: app)
    app.terminate(); app.launch(); openBottomEditor(in: app)
    drafts.tap(); XCTAssertTrue(row.waitForExistence(timeout:5)); row.tap()
    XCTAssertTrue(editor.waitForExistence(timeout:5)); XCTAssertEqual(editor.value as? String, "Morning at the harbor")
  }

  @MainActor func testEditorTranslationLanguageAndDraft() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["CATS_DOGS_EDITOR_QA"] == "1" && endpoint.host == "127.0.0.1",
                      "只在隔离的编辑测试服务中运行。")
    guard #available(iOS 18, *) else { throw XCTSkip("语言选择器需要 iOS 18") }
    continueAfterFailure = false
    let suffix = String(UUID().uuidString.prefix(8)), password = "Coast-" + suffix + "!"
    let email = "translation-" + suffix + "@catsdogs.example"
    let account = try await call("auth/register","POST",["name":"译文" + suffix,"email":email,"password":password,"deviceClass":peerDeviceClass])
    let token = try XCTUnwrap(account["token"] as? String)
    addTeardownBlock { [self] in _ = try await call("me","DELETE",["password":password],token:token) }
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
    app.launch()
    let emailField = app.textFields["auth-email"]
    XCTAssertTrue(emailField.waitForExistence(timeout:12)); emailField.tap(); emailField.typeText(email)
    let pw = app.secureTextFields["auth-password"]; pw.tap(); pw.typeText(password + "\n")
    XCTAssertTrue(app.buttons["new-post"].waitForExistence(timeout:12))
    openBottomEditor(in:app)
    func shot(_ name: String) {
      let image = XCTAttachment(screenshot: app.screenshot()); image.name = "ios-"+name
      image.lifetime = .keepAlways; add(image)
    }
    let language = app.buttons["editor-translation-target"], translate = app.buttons["editor-translate"]
    let field = app.textViews["compose-text"]
    app.buttons["new-standard"].tap()
    XCTAssertTrue(language.waitForExistence(timeout:5))
    XCTAssertFalse(translate.isEnabled)
    language.tap()
    let arabic = app.buttons["translation-target-ar"]
    XCTAssertTrue(arabic.waitForExistence(timeout:9))
    shot("picker")
    let search = app.searchFields.firstMatch
    search.tap(); search.typeText("arabic")
    XCTAssertTrue(arabic.wait(for: \.isHittable, toEqual: true, timeout:4))
    XCTAssertFalse(app.buttons["translation-target-fr"].exists)
    arabic.tap()
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == %@ AND value == %@", "editor-translation-target", "阿拉伯语")).firstMatch.waitForExistence(timeout:5))
    app.buttons["关闭"].tap()
    app.buttons["new-long"].tap()
    XCTAssertTrue(language.waitForExistence(timeout:5))
    XCTAssertEqual(language.value as? String, "阿拉伯语")
    let text = "Today the cat and the dog are playing in the park."
    field.tap(); field.typeText(text)
    if !language.isHittable { app.swipeUp() }
    language.tap()
    let english = app.buttons["translation-target-en"]
    XCTAssertTrue(english.waitForExistence(timeout:6)); english.tap()
    let notice = app.staticTexts["editor-translation-notice"]
    XCTAssertTrue(notice.waitForExistence(timeout:6))
    XCTAssertTrue(notice.label.contains("原文已是英语"))
    XCTAssertEqual(field.value as? String, text)
    shot("editor")
    translate.tap()
    XCTAssertTrue(notice.waitForExistence(timeout:5))
    XCTAssertEqual(field.value as? String, text)
    app.buttons["关闭"].tap()
    app.segmentedControls.buttons.matching(NSPredicate(format:"label BEGINSWITH %@", "草稿")).firstMatch.tap()
    let saved = app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "draft-")).firstMatch
    XCTAssertTrue(saved.waitForExistence(timeout:5)); saved.tap()
    XCTAssertTrue(language.waitForExistence(timeout:5))
    XCTAssertEqual(language.value as? String, "英语")
    XCTAssertEqual(field.value as? String, text)
  }

  @MainActor func testSystemAISettingsAndManualEditing() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["CATS_DOGS_EDITOR_QA"] == "1" && endpoint.host == "127.0.0.1",
                      "在独立本机服务上验证设备功能和手动编辑。")
    continueAfterFailure = false
    let suffix = String(UUID().uuidString.prefix(8)), password = "Coast-" + suffix + "!"
    let email = "ai-" + suffix + "@catsdogs.example"
    let account = try await call("auth/register","POST",["name":"听潮","email":email,"password":password,"deviceClass":peerDeviceClass])
    let token = try XCTUnwrap(account["token"] as? String)
    addTeardownBlock { [self] in _ = try await call("me","DELETE",["password":password],token:token) }
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
    app.launch()
    let emailField = app.textFields["auth-email"]
    XCTAssertTrue(emailField.waitForExistence(timeout:12)); emailField.tap(); emailField.typeText(email)
    let pw = app.secureTextFields["auth-password"]; pw.tap(); pw.typeText(password + "\n")
    XCTAssertTrue(app.buttons["new-post"].waitForExistence(timeout:12))
    openBottomEditor(in:app)
    func shot(_ name:String) {
      let image = XCTAttachment(screenshot:app.screenshot()); image.name = name
      image.lifetime = .keepAlways; add(image)
    }
    func reveal(_ element:XCUIElement) {
      for _ in 0..<5 where !element.exists || !element.isHittable || element.frame.midY > app.frame.maxY-75 { app.swipeUp() }
      XCTAssertTrue(element.waitForExistence(timeout:5)); XCTAssertTrue(element.isHittable)
    }
    func settings() {
      primaryTab("我", in:app).tap()
      if app.switches["ai-master"].exists { return }
      let entry = app.buttons["open-settings"]; reveal(entry); entry.tap()
      XCTAssertTrue(app.buttons["open-ai-settings"].waitForExistence(timeout:6)); app.buttons["open-ai-settings"].tap()
    }
    let master = app.switches["ai-master"]
    settings()
    XCTAssertTrue(master.waitForExistence(timeout:6)); XCTAssertEqual(master.value as? String, "1")
    for name in ["ai-writing","ai-translation","ai-speech"] {
      let preference = app.switches[name]; reveal(preference)
      XCTAssertEqual(preference.value as? String, "1")
      preference.tap(); XCTAssertEqual(preference.value as? String, "0")
      preference.tap(); XCTAssertEqual(preference.value as? String, "1")
    }
    app.swipeDown(); app.swipeDown(); shot("system-ai-settings")
    master.tap(); XCTAssertEqual(master.value as? String,"0")
    XCTAssertFalse(app.switches["ai-writing"].isEnabled); XCTAssertFalse(app.switches["ai-translation"].isEnabled)
    openBottomEditor(in:app)
    let compose = app.buttons["new-standard"]; compose.tap()
    let field = app.textViews["compose-text"]
    XCTAssertTrue(field.waitForExistence(timeout:5)); XCTAssertFalse(app.buttons["editor-writing-tools"].exists)
    XCTAssertFalse(app.staticTexts["editor-writing-unavailable"].exists)
    XCTAssertFalse(app.buttons["editor-translate"].exists)
    XCTAssertFalse(app.buttons["editor-translation-target"].exists)
    field.tap(); field.typeText("Original draft by the sea")
    app.buttons["关闭"].tap(); app.terminate(); app.launch()
    XCTAssertTrue(app.buttons["new-post"].waitForExistence(timeout:12))
    settings(); XCTAssertEqual(master.value as? String,"0")
    openBottomEditor(in:app)
    let drafts = app.segmentedControls.buttons.matching(NSPredicate(format:"label BEGINSWITH %@", "草稿")).firstMatch
    drafts.tap()
    let row = app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "draft-")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout:5)); row.tap()
    XCTAssertTrue(field.waitForExistence(timeout:5)); XCTAssertEqual(field.value as? String,"Original draft by the sea")
    app.buttons["compose-submit"].tap()
    XCTAssertTrue(compose.waitForExistence(timeout:10))
    let published = try await call("posts","GET",token:token)
    XCTAssertTrue(try XCTUnwrap(published["items"] as? [[String:Any]]).contains { $0["text"] as? String == "Original draft by the sea" })
    primaryTab("首页", in:app).tap()
    XCTAssertTrue(app.buttons["new-post"].waitForExistence(timeout:6)); XCTAssertFalse(app.buttons["translation-options-en"].exists)
    settings(); master.tap()
    openBottomEditor(in:app); compose.tap()
    XCTAssertTrue(field.waitForExistence(timeout:5)); field.tap(); field.typeText("Morning light")
    let native = app.buttons["editor-writing-tools"], unavailable = app.staticTexts["editor-writing-unavailable"]
    XCTAssertTrue(native.exists || unavailable.exists)
    shot("system-ai-editor")
    app.buttons["compose-submit"].tap(); XCTAssertTrue(compose.waitForExistence(timeout:10))
    let final = try await call("posts","GET",token:token)
    XCTAssertTrue(try XCTUnwrap(final["items"] as? [[String:Any]]).contains { $0["text"] as? String == "Morning light" })
  }

  @MainActor func testEditingDraftPreviewAndPublishLimits() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["CATS_DOGS_EDITOR_QA"] == "1" && endpoint.host == "127.0.0.1",
                      "在独立本机编辑测试服务上运行。")
    continueAfterFailure = false
    let suffix = UUID().uuidString.prefix(7).lowercased()
    let email = "edit-" + suffix + "@catsdogs.example", password = "Harbor-" + suffix + "!"
    let user = try await call("auth/register","POST",["name":"栖岸","email":email,"password":password,"deviceClass":peerDeviceClass])
    let token = try XCTUnwrap(user["token"] as? String)
    addTeardownBlock { [self] in _ = try await call("me","DELETE",["password":password],token:token) }
    let quote = try await call("posts/quote","POST",["kind":"standard"],token:token)
    let limit = try XCTUnwrap(quote["limit"] as? Int)
    XCTAssertEqual(quote["period"] as? String, "day")
    XCTAssertEqual(limit, 3)
    XCTAssertEqual(quote["remaining"] as? Int, limit)
    let texts = ["潮汐之间的风景","山路上的午后","城市有声手记"]
    let art = try coastFixture()
    var original = "", originalMedia: [String] = []
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
    app.launch()
    let field = app.textFields["auth-email"]
    XCTAssertTrue(field.waitForExistence(timeout:12)); field.tap(); field.typeText(email)
    let pw = app.secureTextFields["auth-password"]; pw.tap(); pw.typeText(password + "\n")
    func studio() { openBottomEditor(in: app) }
    func shot(_ name: String) {
      let image = XCTAttachment(screenshot: app.screenshot()); image.name = "editor-"+name
      image.lifetime = .keepAlways; add(image)
    }
    func show(_ element: XCUIElement) {
      for _ in 0..<6 {
        if element.exists && element.isHittable && element.frame.midY > 105 && element.frame.midY < app.frame.maxY - 55 { return }
        if element.exists && !element.frame.isEmpty && element.frame.midY < 105 { app.swipeDown() } else { app.swipeUp() }
      }
      XCTAssertTrue(element.isHittable)
    }
    studio()
    let allowance = app.descendants(matching: .any).matching(NSPredicate(format:"label CONTAINS %@", "今日短动态剩余 3/3")).firstMatch
    XCTAssertTrue(allowance.waitForExistence(timeout:8))
    shot("workspace")
    for i in 0..<limit {
      let offer = try await call("posts/quote", "POST", ["kind":"standard"], token:token)
      XCTAssertEqual(offer["remaining"] as? Int, limit-i); XCTAssertEqual(offer["allowed"] as? Bool, true)
      var body: [String:Any] = ["requestId":UUID().uuidString,"kind":"standard","text":texts[i % texts.count],"visibility":"private"]
      if i == 0 {
        body["attachments"] = [["kind":"image","dataBase64":art],["kind":"image","dataBase64":art]]
      }
      let post = try await call("posts","POST",body,token:token)
      if i == 0 {
        original = try XCTUnwrap(post["id"] as? String)
        originalMedia = try XCTUnwrap(post["attachments"] as? [[String:Any]]).compactMap { $0["id"] as? String }
      }
    }
    let exhausted = try await call("posts/quote", "POST", ["kind":"standard"], token:token)
    XCTAssertEqual(exhausted["remaining"] as? Int, 0); XCTAssertEqual(exhausted["allowed"] as? Bool, false)
    let longOffer = try await call("posts/quote", "POST", ["kind":"long"], token:token)
    XCTAssertEqual(longOffer["limit"] as? Int, 1)
    XCTAssertEqual(longOffer["period"] as? String, "week")
    XCTAssertEqual(longOffer["allowed"] as? Bool, true)
    let editor = app.textViews["compose-text"]
    app.buttons["new-standard"].tap()
    XCTAssertTrue(editor.waitForExistence(timeout:5)); editor.tap(); editor.typeText("A boardwalk journal")
    app.buttons["关闭"].tap()
    app.buttons["new-long"].tap()
    XCTAssertTrue(editor.waitForExistence(timeout:5)); editor.tap(); editor.typeText("Coastal light. ")
    app.buttons["format-bold"].tap(); editor.typeText("A new tide")
    XCTAssertEqual(editor.value as? String, "Coastal light. **A new tide**")
    app.buttons["关闭"].tap()
    let drafts = app.segmentedControls.buttons.matching(NSPredicate(format:"label BEGINSWITH %@", "草稿")).firstMatch
    XCTAssertTrue(drafts.waitForExistence(timeout:4)); drafts.tap()
    let row = app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "draft-")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout:4))
    XCTAssertEqual(app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "draft-")).count, 2); shot("drafts")
    row.tap()
    XCTAssertTrue(editor.waitForExistence(timeout:5)); XCTAssertTrue((editor.value as? String)?.contains("**") == true)
    app.terminate(); app.launch()
    studio(); drafts.tap(); XCTAssertTrue(row.waitForExistence(timeout:5)); row.tap()
    XCTAssertTrue(editor.waitForExistence(timeout:5)); XCTAssertTrue((editor.value as? String)?.contains("Coastal light") == true)
    XCTAssertFalse(app.buttons["compose-submit"].isEnabled)
    let title = app.textFields["article-title-field"]
    show(title); title.tap(); title.typeText("The coast")
    let lead = app.textFields["article-lead-field"]
    show(lead); lead.tap(); lead.typeText("A quiet morning")
    let pick = app.buttons["pick-article-cover"]; show(pick); pick.tap()
    func choosePhoto(_ index: Int) {
      let candidate = app.images.matching(NSPredicate(format: "label BEGINSWITH %@ AND identifier != %@", "照片", "photo")).element(boundBy: index)
      XCTAssertTrue(candidate.waitForExistence(timeout: 12))
      for _ in 0..<2 {
        let cell = candidate.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: cell.midX, dy: cell.midY)).tap()
        if candidate.waitForNonExistence(timeout: 3) { return }
      }
      XCTFail("系统图库未返回选中的照片")
    }
    choosePhoto(0)
    XCTAssertTrue(app.buttons["edit-cover"].waitForExistence(timeout: 9))
    shot("article")
    XCTAssertFalse(app.buttons["editor-option-grid4"].exists)
    let insert = app.buttons["pick-post-media"]; show(insert); insert.tap()
    choosePhoto(1)
    let anchor = app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "place-media-")).firstMatch
    XCTAssertTrue(anchor.waitForExistence(timeout: 7)); show(anchor); anchor.tap()
    let above = app.buttons["paragraph-0"]
    XCTAssertTrue(above.waitForExistence(timeout: 6)); above.tap()
    let preview = app.buttons["editor-preview"]; show(preview); preview.tap()
    XCTAssertTrue(app.navigationBars["发布预览"].waitForExistence(timeout:4))
    shot("long-card")
    app.segmentedControls.buttons["全文"].tap()
    shot("long-body")
    app.buttons["preview-done"].tap()
    let submit = app.buttons["compose-submit"]; submit.tap()
    let reviewPrompt = app.alerts["待审核，仅自己可见"]
    if reviewPrompt.waitForExistence(timeout: 5) { reviewPrompt.buttons["完成"].tap() }
    XCTAssertTrue(app.buttons["new-standard"].waitForExistence(timeout:10))
    XCTAssertTrue(editor.waitForNonExistence(timeout: 6))
    let weekly = try await call("posts/quote","POST",["kind":"long"],token:token)
    XCTAssertEqual(weekly["remaining"] as? Int,0)
    XCTAssertEqual(weekly["allowed"] as? Bool,false)
    app.segmentedControls.buttons["已发布"].tap()
    let editLong = app.buttons.matching(NSPredicate(
      format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "edit-post-", "The coast")).firstMatch
    XCTAssertTrue(editLong.waitForExistence(timeout: 8))
    let longID = String(editLong.identifier.dropFirst("edit-post-".count))
    let published = try await call("posts/"+longID,"GET",token:token)
    XCTAssertEqual(published["articleTitle"] as? String,"The coast")
    XCTAssertEqual(published["articleLead"] as? String,"A quiet morning")
    XCTAssertEqual(published["mediaParagraphs"] as? [Int],[0])
    show(editLong); editLong.tap()
    XCTAssertTrue(editor.waitForExistence(timeout:5)); editor.tap(); editor.typeText(" revision")
    submit.tap()
    if reviewPrompt.waitForExistence(timeout: 5) { reviewPrompt.buttons["完成"].tap() }
    XCTAssertTrue(app.buttons["new-standard"].waitForExistence(timeout:10))
    app.buttons["new-standard"].tap()
    XCTAssertTrue(editor.waitForExistence(timeout:5)); editor.tap(); editor.typeText("Evening tide")
    submit.tap()
    let blocked = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "今日短动态已达上限")).firstMatch
    XCTAssertTrue(blocked.waitForExistence(timeout:6))
    let beforeRetry = try await call("posts", "GET", token:token)
    XCTAssertFalse((try XCTUnwrap(beforeRetry["items"] as? [[String:Any]])).contains { $0["text"] as? String == "Evening tide" })
    app.buttons["关闭"].tap()
    XCTAssertTrue(app.buttons["new-standard"].waitForExistence(timeout:10))
    let privatePost = app.buttons["edit-post-"+original]
    show(privatePost); privatePost.tap()
    let grid = app.buttons["editor-option-grid4"]; show(grid); grid.tap()
    let forward = app.buttons["edit-image-1"]; show(forward)
    let first = app.buttons["edit-image-0"]
    forward.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).press(forDuration: 0.85,
      thenDragTo: first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)), withVelocity: .slow, thenHoldForDuration: 0.5)
    let place = app.segmentedControls.buttons["正文上方"]; show(place); place.tap()
    let layout = app.buttons["editor-option-horizontal"]; show(layout); layout.tap(); XCTAssertTrue(layout.isSelected, app.debugDescription)
    let review = app.buttons["editor-preview"]; show(review); review.tap()
    XCTAssertTrue(app.navigationBars["发布预览"].waitForExistence(timeout:4))
    shot("media-preview"); app.buttons["preview-done"].tap()
    submit.tap(); XCTAssertTrue(app.buttons["new-standard"].waitForExistence(timeout:10))
    let updated = try await call("posts/"+original,"GET",token:token)
    XCTAssertEqual(updated["placement"] as? String,"before"); XCTAssertEqual(updated["layout"] as? String,"horizontal")
    let media = try XCTUnwrap(updated["attachments"] as? [[String:Any]]).compactMap { $0["id"] as? String }
    XCTAssertEqual(media, Array(originalMedia.reversed()))
    show(privatePost); privatePost.tap()
    XCTAssertTrue(editor.waitForExistence(timeout:5)); editor.tap(); editor.typeText(" Last light")
    let version = try XCTUnwrap(updated["version"] as? Int)
    _ = try await call("posts/"+original, "PATCH", ["requestId":UUID().uuidString, "version":version, "text":"另一台设备保存的修订"], token:token)
    submit.tap()
    let acknowledge = app.buttons["保留我的修改，基于此版本继续"]
    XCTAssertTrue(acknowledge.waitForExistence(timeout:8)); show(acknowledge); acknowledge.tap()
    submit.tap(); XCTAssertTrue(app.buttons["new-standard"].waitForExistence(timeout:10))
    let resolved = try await call("posts/"+original,"GET",token:token)
    XCTAssertTrue((resolved["text"] as? String)?.contains("Last light") == true)
    XCTAssertEqual(resolved["version"] as? Int, version + 2)
    for kind in ["standard", "long"] {
      let quota = try await call("posts/quote","POST",["kind":kind],token:token)
      XCTAssertEqual(quota["remaining"] as? Int,0)
    }
  }
}

extension MobileFlowTests {
  @MainActor func testStickerDraftPublishAndComment() async throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["CATS_DOGS_EDITOR_QA"] == "1" && endpoint.host == "127.0.0.1",
      "仅在本机隔离服务上验证表情和草稿。")
    continueAfterFailure = false

    let suffix = UUID().uuidString.prefix(8).lowercased()
    let email = "writer-" + suffix + "@catsdogs.example"
    let password = "Shore-" + suffix + "!"
    func createUser(_ name: String, _ address: String) async throws -> (String, String) {
      let result = try await call("auth/register", "POST", [
        "name": name, "email": address, "password": password, "deviceClass": peerDeviceClass,
      ])
      let token = try XCTUnwrap(result["token"] as? String)
      addTeardownBlock { [self] in
        _ = try await call("me", "DELETE", ["password": password], token: token)
      }
      return (token, try XCTUnwrap((result["user"] as? [String: Any])?["id"] as? String))
    }

    let (_, authorID) = try await createUser("晴岛", email)
    let (reader, _) = try await createUser("浅夏", "reader-" + suffix + "@catsdogs.example")
    if hasFixtureReviewer {
      let coast = try await createFixturePost([
        "requestId": suffix, "text": "沿海岸散步", "visibility": "public", "imageBase64": try coastFixture(),
      ], token: reader)
      try await awaitPublished(try XCTUnwrap(coast["id"] as? String), author: reader)
    }
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    func capture(_ name: String) async throws {
      try await Task.sleep(for: .milliseconds(400))
      let image = XCTAttachment(screenshot: app.screenshot())
      image.name = "stickers-" + name
      image.lifetime = .keepAlways
      add(image)
    }
    func reveal(_ element: XCUIElement) {
      XCTAssertTrue(element.waitForExistence(timeout: 6))
      for _ in 0..<3 where !element.isHittable { app.swipeUp() }
      XCTAssertTrue(element.isHittable)
    }
    func select(_ species: String, _ number: String, from entry: String, screenshot: String? = nil) async throws {
      let trigger = app.buttons[entry]
      reveal(trigger)
      trigger.tap()
      let category = app.buttons["stickers-" + species].firstMatch
      XCTAssertTrue(category.waitForExistence(timeout: 6))
      category.tap()
      let cell = app.buttons["sticker_" + species + "_" + number].firstMatch
      reveal(cell)
      if entry == "post-stickers" {
        let prefix = "sticker_" + species + "_"
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        let moods = ["开心", "大笑", "比心", "害羞", "得意", "委屈", "生气", "震惊", "疑问", "困了", "加油", "再见"]
        XCTAssertEqual(choices.count, moods.count)
        for (index, mood) in moods.enumerated() {
          let option = app.buttons[prefix + String(format: "%02d", index + 1)].firstMatch
          XCTAssertEqual(option.label, (species == "cat" ? "猫猫" : "狗狗") + mood)
        }
      }
      if let screenshot { try await capture(screenshot) }
      cell.tap()
      XCTAssertTrue(cell.waitForNonExistence(timeout: 5))
    }
    func graphic(_ text: String) -> XCUIElement {
      app.descendants(matching: .any).matching(
        NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "sticker-content", text)
      ).firstMatch
    }

    app.launch()
    let field = app.textFields["auth-email"]
    XCTAssertTrue(field.waitForExistence(timeout: 15))
    field.tap(); field.typeText(email)
    let secret = app.secureTextFields["auth-password"]
    secret.tap(); secret.typeText(password + "\n")
    let compose = app.buttons["new-post"]
    XCTAssertTrue(compose.waitForExistence(timeout: 15))
    // Relaunch to dismiss system password suggestions before capturing the composer.
    app.terminate(); app.launch()
    XCTAssertTrue(compose.waitForExistence(timeout: 12))
    compose.tap()
    let editor = app.textViews["compose-text"]
    XCTAssertTrue(editor.waitForExistence(timeout: 6))
    let prefix = "今天也要开心"
    let body = prefix + "[猫猫比心][狗狗开心]"
    editor.tap(); editor.typeText(prefix)
    try await select("cat", "03", from: "post-stickers", screenshot: "cats")
    try await select("dog", "01", from: "post-stickers", screenshot: "dogs")
    try await capture("composer")
    app.buttons["关闭"].tap()
    XCTAssertTrue(compose.waitForExistence(timeout: 6))

    app.terminate(); app.launch()
    openBottomEditor(in: app)
    let drafts = app.segmentedControls.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "草稿")).firstMatch
    XCTAssertTrue(drafts.waitForExistence(timeout: 5)); drafts.tap()
    let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "draft-")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 6)); row.tap()
    XCTAssertTrue(editor.waitForExistence(timeout: 6))
    XCTAssertEqual(editor.value as? String, body)
    try await capture("restored")
    let preview = app.buttons["editor-preview"]
    reveal(preview); preview.tap()
    XCTAssertTrue(app.navigationBars["发布预览"].waitForExistence(timeout: 6))
    XCTAssertTrue(graphic(body).waitForExistence(timeout: 6))
    try await capture("preview")
    app.buttons["preview-done"].tap()
    app.buttons["compose-submit"].tap()
    XCTAssertTrue(app.buttons["new-standard"].waitForExistence(timeout: 12))

    let feed = try await call("posts", "GET", token: reader)
    let own = try XCTUnwrap(feed["items"] as? [[String: Any]]).filter { $0["authorId"] as? String == authorID }
    XCTAssertEqual(own.count, 1)
    XCTAssertEqual(own[0]["text"] as? String, body)
    let postID = try XCTUnwrap(own[0]["id"] as? String)
    primaryTab("首页", in: app).tap()
    let post = app.buttons["post-" + postID]
    XCTAssertTrue(post.waitForExistence(timeout: 8))
    try await capture("feed")
    post.tap()
    XCTAssertTrue(graphic(body).waitForExistence(timeout: 6))

    let send = app.buttons["comment-submit"]
    XCTAssertTrue(send.waitForExistence(timeout: 5))
    XCTAssertFalse(send.isEnabled)
    try await select("dog", "11", from: "comment-stickers", screenshot: "comment-picker")
    XCTAssertTrue(send.isEnabled)
    try await capture("comment-editor")
    send.tap()
    let comment = "[狗狗加油]"
    XCTAssertTrue(graphic(comment).waitForExistence(timeout: 8))
    XCTAssertGreaterThan(graphic(comment).frame.height, 60, "纯表情评论应以大图显示")
    try await capture("comment")
    let page = try await call("posts/" + postID + "/comments", "GET", token: reader)
    let replies = try XCTUnwrap(page["items"] as? [[String: Any]])
    XCTAssertEqual(replies.count, 1)
    XCTAssertEqual(replies[0]["text"] as? String, comment)
    app.terminate(); app.launch()
    XCTAssertTrue(post.waitForExistence(timeout: 10)); post.tap()
    XCTAssertTrue(graphic(comment).waitForExistence(timeout: 8))
    try await capture("reloaded")
  }
}
