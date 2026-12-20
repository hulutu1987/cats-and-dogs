import UIKit
import XCTest

extension MobileFlowTests {
  @MainActor func testSocialFeatures() async throws {
    try XCTSkipUnless(hasFixtureReviewer && endpoint.host == "127.0.0.1", "需使用独立的图文测试服务")
    continueAfterFailure = false
    let suffix = UUID().uuidString.prefix(8).lowercased()
    let password = "Harbor-" + suffix + "!"
    let address = "reader-" + suffix + "@social.example"
    func account(_ email: String, _ name: String) async throws -> (id: String, token: String) {
      let response = try await call("auth/register", "POST", [
        "name":name, "email":email, "password":password, "deviceClass":peerDeviceClass])
      let token = try XCTUnwrap(response["token"] as? String)
      let id = try XCTUnwrap((response["user"] as? [String:Any])?["id"] as? String)
      addTeardownBlock { [self] in _ = try await call("me","DELETE",["password":password],token:token) }
      return (id, token)
    }
    let me = try await account(address,"蓝莓")
    let a = try await account("author-" + suffix + "@social.example","栗子")
    let b = try await account("friend-" + suffix + "@social.example","安安")
    let general = try await createFixturePost(["text":"#晨跑 一起去公园走走。","visibility":"public","requestId":UUID().uuidString], token:me.token)
    let dog = try XCTUnwrap(general["id"] as? String)
    let coast = try await createFixturePost(["text":"#海岸手记 海边的午后。","visibility":"public","requestId":UUID().uuidString,"imageBase64":try coastFixture()],token:a.token)
    let cat = try XCTUnwrap(coast["id"] as? String)
    try await awaitPublished(cat, author:a.token)
    _ = try await call("posts/"+cat+"/reaction","PUT",["value":1],token:b.token)
    _ = try await call("posts/"+dog+"/reaction","PUT",["value":-1],token:a.token)
    _ = try await call("users/"+me.id+"/follow","PUT",["postId":dog],token:a.token)
    _ = try await call("users/"+me.id+"/follow","PUT",["postId":dog],token:b.token)
    _ = try await call("users/"+b.id+"/follow","PUT",[:],token:me.token)
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
    app.launch()
    try await profileLogin(app,email:address,password:password)
    func capture(_ name:String) {
      let shot = XCTAttachment(screenshot:app.screenshot())
      shot.name = "social-" + name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func tap(_ button:XCUIElement) {
      XCTAssertTrue(button.waitForExistence(timeout:8), button.description)
      button.tap()
    }
    tap(app.buttons["author-for-post-" + cat])
    let follow = app.buttons["follow-" + a.id]
    XCTAssertTrue(follow.waitForExistence(timeout:8))
    XCTAssertEqual(follow.label,"回关")
    follow.tap()
    XCTAssertTrue(follow.wait(for:\.label,toEqual:"互相关注",timeout:10))
    capture("profile")
    navigateBack(in:app)
    tap(app.buttons["repost-"+cat])
    let confirm = app.buttons["confirm-repost"]
    XCTAssertTrue(confirm.waitForExistence(timeout:8))
    capture("confirmation")
    confirm.tap()
    var repost: String?
    for _ in 0..<30 {
      let page = try await call("posts","GET",token:me.token)
      let rows = try XCTUnwrap(page["items"] as? [[String:Any]])
      repost = rows.first { $0["originalId"] as? String == cat }?["id"] as? String
      if repost != nil { break }
      try await Task.sleep(for:.milliseconds(200))
    }
    let card = app.buttons["original-" + (try XCTUnwrap(repost))]
    XCTAssertTrue(card.waitForExistence(timeout:8))
    try await Task.sleep(for:.milliseconds(500))
    capture("repost")
    card.tap()
    XCTAssertTrue(app.navigationBars["帖子详情"].waitForExistence(timeout:8))
    XCTAssertTrue(app.staticTexts["栗子"].waitForExistence(timeout:7) || app.buttons["栗子"].exists)
    navigateBack(in:app)
    tap(primaryTab("热榜",in:app))
    let catTopic = app.buttons["trend-海岸手记"]
    let dogTopic = app.buttons["trend-晨跑"]
    XCTAssertTrue(catTopic.waitForExistence(timeout:8))
    XCTAssertTrue(dogTopic.exists)
    capture("all")
    tap(app.segmentedControls.buttons["猫系"])
    XCTAssertTrue(catTopic.waitForExistence(timeout:5))
    XCTAssertFalse(dogTopic.exists)
    capture("cats")
    tap(app.segmentedControls.buttons["狗系"])
    XCTAssertTrue(dogTopic.waitForExistence(timeout:5))
    XCTAssertFalse(catTopic.exists)
    capture("dogs")
    dogTopic.tap()
    XCTAssertTrue(app.buttons["clear-feed-topic"].waitForExistence(timeout:7))
    XCTAssertTrue(app.buttons["post-" + dog].waitForExistence(timeout:7))
    capture("filtered")
    tap(primaryTab("我",in:app))
    let following = app.buttons["connections-following"]
    XCTAssertTrue(following.waitForExistence(timeout:8))
    XCTAssertEqual(following.value as? String,"2")
    capture("me")
    tap(following)
    let ann = app.buttons["connection-" + b.id]
    let lee = app.buttons["connection-" + a.id]
    XCTAssertTrue(ann.waitForExistence(timeout:7))
    XCTAssertTrue(lee.waitForExistence(timeout:7))
    XCTAssertLessThan(ann.frame.minY,lee.frame.minY)
    capture("following")
    let field = app.searchFields.firstMatch
    tap(field)
    field.typeText("lizi")
    XCTAssertTrue(lee.waitForExistence(timeout:6))
    XCTAssertTrue(ann.waitForNonExistence(timeout:5))
    capture("search")
    tap(lee)
    XCTAssertTrue(follow.waitForExistence(timeout:7))
    XCTAssertEqual(follow.label,"互相关注")
    navigateBack(in:app)
    let followers = app.buttons["connections-followers"]
    for _ in 0..<2 where !followers.waitForExistence(timeout:1) { navigateBack(in:app) }
    tap(followers)
    XCTAssertTrue(lee.waitForExistence(timeout:7))
    capture("followers")
    tap(follow)
    XCTAssertTrue(follow.wait(for:\.label,toEqual:"回关",timeout:8))
    let final = try await call("me","GET",token:me.token)
    XCTAssertEqual(final["followingCount"] as? Int,1)
    XCTAssertEqual(final["followerCount"] as? Int,2)
    capture("removed")
  }
}
