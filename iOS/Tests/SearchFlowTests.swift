import XCTest

extension MobileFlowTests {
  @MainActor func testSearchHintsFuzzyAndTopicNavigation() async throws {
    try XCTSkipUnless(hasFixtureReviewer && endpoint.host == "127.0.0.1", "使用本机临时数据")
    continueAfterFailure = false
    let suffix = String(UUID().uuidString.prefix(8)).lowercased()
    let password = "Gallery-" + suffix + "!"
    let email = "explore-" + suffix + "@search.example"

    func account(_ address: String, _ name: String) async throws -> String {
      let credentials = try await call("auth/register", "POST", [
        "name":name, "email":address, "password":password, "deviceClass":peerDeviceClass])
      let token = try XCTUnwrap(credentials["token"] as? String)
      addTeardownBlock { [self] in _ = try await call("me","DELETE",["password":password],token:token) }
      return token
    }

    let reader = try await account(email,"木瓜牛奶")
    let first = try await account("first-" + email,"橘子汽水")
    let second = try await account("second-" + email,"椰子")
    func publish(_ text: String, author: String) async throws -> String {
      let result = try await createFixturePost(["text":text, "visibility":"public",
        "requestId":UUID().uuidString],token:author)
      return try XCTUnwrap(result["id"] as? String)
    }
    let garden = try await publish("#GardenWalk 雨后的花园，猫咪躲在绣球花下面。",author:first)
    _ = try await publish("#海岸手记 潮水退了，沙滩上有一串小脚印。",author:first)
    _ = try await publish("#街头摄影 旧街口的早餐摊开张了。",author:first)
    _ = try await publish("#猫咪日常 阿橘今天又把纸箱当成家。",author:second)
    _ = try await publish("#周末骑行 骑车去河边吹风。",author:second)
    let hot = try await publish("#带狗去野餐 装好狗粮和水，向草地出发。",author:second)
    _ = try await call("posts/"+garden+"/view","PUT",[:],token:reader)
    _ = try await call("posts/"+hot+"/reaction","PUT",["value":-1],token:first)
    let board = try await call("trends","GET",token:reader)
    let personal = try XCTUnwrap(board["searchSuggestions"] as? [[String:Any]])
    XCTAssertEqual(personal.first?["topic"] as? String,"GardenWalk")
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
    app.launch()
    try await profileLogin(app,email:email,password:password)
    func capture(_ name:String) {
      let shot = XCTAttachment(screenshot:app.screenshot())
      shot.name = "discovery-" + name
      shot.lifetime = .keepAlways
      add(shot)
    }
    let field = app.searchFields.firstMatch
    app.buttons["搜索帖子"].tap()
    XCTAssertTrue(app.buttons["trend-GardenWalk"].waitForExistence(timeout:8))
    XCTAssertTrue(field.waitForExistence(timeout:5))
    capture("idle")
    field.tap()
    let suggested = app.buttons["suggested-topic-GardenWalk"]
    XCTAssertTrue(suggested.waitForExistence(timeout:5))
    XCTAssertTrue(app.buttons["hot-topic-带狗去野餐"].exists)
    capture("dropdown")
    field.typeText("gardnwalk")
    let row = app.buttons["related-topic-GardenWalk"]
    XCTAssertTrue(row.waitForExistence(timeout:4))
    XCTAssertTrue(app.buttons["post-"+garden].waitForExistence(timeout:6))
    XCTAssertFalse(app.buttons["post-"+hot].exists)
    capture("typed")
    row.tap()
    XCTAssertTrue(app.buttons["clear-feed-topic"].waitForExistence(timeout:6))
    XCTAssertTrue(app.buttons["post-"+garden].waitForExistence(timeout:6))
    XCTAssertFalse(app.buttons["post-"+hot].exists)
    capture("filtered")
    primaryTab("热榜",in:app).tap()
    XCTAssertTrue(app.buttons["trend-带狗去野餐"].waitForExistence(timeout:6))
    field.tap()
    let hit = app.buttons["hot-topic-带狗去野餐"]
    XCTAssertTrue(hit.waitForExistence(timeout:5))
    hit.tap()
    XCTAssertTrue(app.buttons["post-"+hot].waitForExistence(timeout:6))
    XCTAssertFalse(app.buttons["post-"+garden].exists)
  }
}
