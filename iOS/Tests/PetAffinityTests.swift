import XCTest

extension MobileFlowTests {
  @MainActor func testPetVotesAndAutomaticAffinity() async throws {
    try XCTSkipUnless(endpoint.host == "127.0.0.1" && ProcessInfo.processInfo.environment["CATS_DOGS_PET_QA"] == "1",
                      "仅用隔离回环服务和临时测试账号验证猫狗互动。")
    continueAfterFailure = false
    let run = UUID().uuidString.prefix(10).lowercased()
    let password = "Harbor-9" + run
    let app = XCUIApplication()
    func email(_ tag: String) -> String { "\(tag)-\(run)@pet.example" }
    @MainActor func register(_ tag: String, _ name: String) async throws -> String {
      let result = try await call("auth/register", "POST", [
        "name": name, "email": email(tag), "password": password, "deviceClass": peerDeviceClass,
      ])
      let token = try XCTUnwrap(result["token"] as? String)
      addTeardownBlock { [self] in
        _ = try await call("me", "DELETE", ["password": password], token: token)
      }
      return token
    }
    func post(_ token: String, _ body: String, _ city: String, _ model: String) async throws -> String {
      let result = try await createFixturePost([
        "text": body, "visibility": "public", "requestId": UUID().uuidString,
        "deviceModel": model, "locationCity": city,
      ], token: token)
      return try XCTUnwrap(result["id"] as? String)
    }
    @MainActor func capture(_ name: String) {
      let image = XCTAttachment(screenshot: app.screenshot())
      image.name = "pet-" + name
      image.lifetime = .keepAlways
      add(image)
    }
    let reader = try await register("reader", "林小满")
    let friend = try await register("friend", "小舟")
    let walker = try await register("walker", "许安")
    let painter = try await register("painter", "云栖")
    _ = try await call("me", "PATCH", ["name": "林小满", "bio": "和橘猫一起，收集日常的小确幸。"], token: reader)

    func affinity() async throws -> (cat: Int, dog: Int, samples: Int, camp: String) {
      let result = try await call("me", "GET", token: reader)
      let profile = try XCTUnwrap(result["petAffinity"] as? [String: Any])
      return (try XCTUnwrap(profile["cat"] as? Int), try XCTUnwrap(profile["dog"] as? Int),
              try XCTUnwrap(profile["samples"] as? Int), try XCTUnwrap(profile["camp"] as? String))
    }
    let initial = try await affinity()
    XCTAssertEqual(initial.samples, 0)
    XCTAssertEqual(initial.cat, 50)
    XCTAssertEqual(initial.dog, 50)
    XCTAssertEqual(initial.camp, "exploring")

    _ = try await post(reader, "今天留了一朵桂花，夹在还没读完的书里。", "杭州", "iPhone 16 Pro")
    let sketch = try await post(friend, "速写本里的小家伙，画到一半就睡着了。[猫猫困了]", "苏州", "iPhone 17")
    let walk = try await post(walker, "今天的散步走了两遍同一条小路。小狗坚持说，第二遍才是探险。[狗狗得意]", "成都", "iPhone 17 Pro")
    let window = try await post(painter, "把窗台让给了橘猫。我负责煮咖啡，它负责晒太阳。[猫猫开心]", "上海", "iPhone 16")
    let thread = "posts/" + window + "/comments"
    let reply = try await call(thread, "POST", [
      "text": "这张窗台的长期饭票，我也想要。[猫猫比心]", "requestId": UUID().uuidString,
    ], token: friend)
    let replyID = try XCTUnwrap(reply["id"] as? String)
    _ = try await call(thread, "POST", [
      "text": "我家那位还会把尾巴搭在杯子旁边。", "requestId": UUID().uuidString,
    ], token: reader)

    // Independent accounts supply both counts before the reader picks a button.
    for (target, cat, dog) in [(window, friend, walker), (walk, painter, reader), (sketch, walker, painter)] {
      _ = try await call("posts/" + target + "/reaction", "PUT", ["value": 1], token: cat)
      _ = try await call("posts/" + target + "/reaction", "PUT", ["value": -1], token: dog)
    }
    _ = try await call(thread + "/" + replyID + "/reaction", "PUT", ["value": -1], token: painter)
    let seeded = try await affinity()
    XCTAssertEqual(seeded.samples, 3) // Own original, one comment, one dog vote.
    XCTAssertEqual(seeded.cat, 33)
    XCTAssertEqual(seeded.dog, 67)
    XCTAssertEqual(seeded.camp, "dog")

    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    try await profileLogin(app, email: email("reader"), password: password)
    let topPost = app.buttons["post-" + window]
    XCTAssertTrue(topPost.waitForExistence(timeout: 12))

    // Verify both counts, selection and persisted state together after each transition.
    @MainActor func verify(_ selection: Int, comment: Bool = false) async throws {
      let prefix = comment ? "comment-" : ""
      let identifier = comment ? replyID : window
      let cats = (comment ? 0 : 1) + (selection == 1 ? 1 : 0)
      let dogs = 1 + (selection == -1 ? 1 : 0)
      for (buttonID, title, count, selected) in [("like-", "猫猫赞", cats, selection == 1),
                                                 ("dislike-", "狗狗赞", dogs, selection == -1)] {
        let button = app.buttons[prefix + buttonID + identifier]
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        let expected = NSPredicate(format: "value == %@ AND enabled == true", String(count))
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: expected, object: button)], timeout: 8)
        XCTAssertEqual(button.label, title)
        XCTAssertEqual(button.isSelected, selected)
      }
      let path = comment ? thread + "/" + replyID : "posts/" + window
      let saved = try await call(path, "GET", token: reader)
      XCTAssertEqual(saved["myReaction"] as? Int, selection)
      XCTAssertEqual(saved["likes"] as? Int, cats)
      XCTAssertEqual(saved["dislikes"] as? Int, dogs)
    }
    try await verify(0)
    let cat = app.buttons["like-" + window], dog = app.buttons["dislike-" + window]
    cat.tap(); try await verify(1)
    dog.tap(); try await verify(-1)
    dog.tap(); try await verify(0)
    cat.tap(); try await verify(1)
    capture("feed")

    topPost.tap()
    XCTAssertTrue(app.navigationBars["帖子详情"].waitForExistence(timeout: 8))
    try await verify(1)
    dog.tap(); try await verify(-1)
    cat.tap(); try await verify(1)
    cat.tap(); try await verify(0)
    cat.tap(); try await verify(1)
    let commentDog = app.buttons["comment-dislike-" + replyID]
    XCTAssertTrue(commentDog.waitForExistence(timeout: 8))
    if !commentDog.isHittable { app.scrollViews.firstMatch.swipeUp() }
    commentDog.tap(); try await verify(-1, comment: true)
    app.buttons["comment-like-" + replyID].tap(); try await verify(1, comment: true)
    capture("detail")

    navigateBack(in: app)
    XCTAssertTrue(topPost.waitForExistence(timeout: 8))
    try await verify(1)
    primaryTab("我", in: app).tap()
    let card = app.buttons["pet-affinity"]
    XCTAssertTrue(card.waitForExistence(timeout: 10))
    let final = try await affinity()
    // Successful reads add a cat sample per original per UTC day. Only two dog samples
    // remain: the original comment and dog vote for the walk. Toggling cannot add samples.
    XCTAssertGreaterThanOrEqual(final.samples, 5)
    XCTAssertEqual(final.cat, ((final.samples - 2) * 100 + final.samples / 2) / final.samples)
    XCTAssertEqual(final.cat + final.dog, 100)
    XCTAssertEqual(final.camp, "cat")
    let percentages = "猫系 \(final.cat)%，狗系 \(final.dog)%"
    let rendered = NSPredicate(format: "value CONTAINS %@", percentages)
    await fulfillment(of: [XCTNSPredicateExpectation(predicate: rendered, object: card)], timeout: 14)
    XCTAssertEqual(card.label, "猫狗兴趣值")
    capture("profile")
    card.tap()
    let rules = app.descendants(matching: .any)["pet-affinity-rules"].firstMatch
    XCTAssertTrue(rules.waitForExistence(timeout: 8))
    XCTAssertFalse(app.segmentedControls.firstMatch.exists)
    XCTAssertFalse(app.pickers.firstMatch.exists)
    XCTAssertFalse(app.switches.firstMatch.exists)
    XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label IN %@", ["选择猫系", "选择狗系", "加入猫系", "加入狗系"])).firstMatch.exists)
    capture("rules")
    app.buttons["完成"].firstMatch.tap()
    primaryTab("热榜", in: app).tap()
    let topic = app.buttons["trend-把窗台让给了橘猫"]
    XCTAssertTrue(topic.waitForExistence(timeout: 12))
    XCTAssertTrue(topic.label.contains("猫猫赞 2，狗狗赞 1"))
    capture("trends")
    topic.tap()
    XCTAssertTrue(app.buttons["clear-feed-topic"].waitForExistence(timeout: 8))
    XCTAssertTrue(topPost.waitForExistence(timeout: 8))
    let unchanged = try await affinity()
    XCTAssertEqual(unchanged.samples, final.samples)
    XCTAssertEqual(unchanged.camp, final.camp)
  }
}
