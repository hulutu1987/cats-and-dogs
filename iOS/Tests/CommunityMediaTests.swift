import AVFoundation
import UIKit
import XCTest

extension MobileFlowTests {
  @MainActor func testTopicVideoVoiceAndMediaLabel() async throws {
    try requireCommunityFixtures()
    continueAfterFailure = false
    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let fixture = docs.appendingPathComponent("community-fixtures", isDirectory: true)
    try XCTSkipUnless(
      FileManager.default.fileExists(atPath: fixture.appendingPathComponent("coast.mp4").path),
      "需要独立社区媒体测试素材。")
    let suffix = String(UUID().uuidString.prefix(8))
    let pass = "Media-" + suffix
    let email = suffix + "@media.example"
    let actor = try await call(
      "auth/register", "POST",
      ["email": email, "password": pass, "name": "松岸", "deviceClass": peerDeviceClass])
    let viewer = try XCTUnwrap(actor["token"] as? String)
    let writer = try await call(
      "auth/register", "POST",
      ["email": "art-" + email, "password": pass, "name": "禾青", "deviceClass": peerDeviceClass])
    let author = try XCTUnwrap(writer["token"] as? String)
    addTeardownBlock { [self] in
      _ = try await call("me", "DELETE", ["password": pass], token: viewer)
      _ = try await call("me", "DELETE", ["password": pass], token: author)
    }
    let topic = UIDevice.current.userInterfaceIdiom == .pad ? "海岸手记" : "海边社区"
    func data(_ name: String) throws -> String {
      try Data(contentsOf: fixture.appendingPathComponent(name)).base64EncodedString()
    }
    let common = ["visibility": "public"]
    let other = try await call(
      "posts", "POST",
      common.merging(["requestId": UUID().uuidString, "text": "#街角日记 雨停了。"]) { _, b in b },
      token: author)
    let movie = try await call(
      "posts", "POST",
      common.merging([
        "requestId": UUID().uuidString, "text": "#" + topic + " 海面上掠过一道光。",
        "videoBase64": try data("coast.mp4"),
      ]) { _, b in b }, token: author)
    let movieID = try XCTUnwrap(movie["id"] as? String)
    try await awaitPublished(movieID, author: author)
    let picture = try await call(
      "posts", "POST",
      common.merging([
        "requestId": UUID().uuidString, "text": "#" + topic + " 海边的午后。",
        "imageBase64": try coastFixture(),
      ]) { _, b in b }, token: author)
    let photoID = try XCTUnwrap(picture["id"] as? String)
    try await awaitPublished(photoID, author: author)
    XCTAssertNil(picture["aiLabel"] as? String)
    let voice = try await call(
      "posts/" + movieID + "/comments", "POST",
      [
        "requestId": UUID().uuidString,
        "text": "The sun is shining today. Let us take a walk by the sea.",
        "audioBase64": try data("narration.m4a"),
      ], token: author)
    XCTAssertNotNil(voice["audioPath"] as? String)
    try await awaitPublished(movieID, author: author, voice: try XCTUnwrap(voice["id"] as? String))
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    let field = app.textFields["auth-email"]
    XCTAssertTrue(field.waitForExistence(timeout: 12))
    field.tap()
    field.typeText(email)
    let pwd = app.secureTextFields["auth-password"]
    pwd.tap()
    pwd.typeText(pass + "\n")
    let card = app.buttons["post-" + photoID]
    XCTAssertTrue(card.waitForExistence(timeout: 12))
    app.terminate()
    app.launch()
    XCTAssertTrue(card.waitForExistence(timeout: 8))
    let trend = app.buttons["trend-" + topic]
    app.buttons["搜索帖子"].tap()
    XCTAssertTrue(trend.waitForExistence(timeout: 8))
    navigateBack(in: app)
    let homeTab = primaryTab("首页", in: app)
    let trendsTab = primaryTab("热榜", in: app)
    let meTab = primaryTab("我", in: app)
    XCTAssertTrue(trendsTab.exists)
    XCTAssertGreaterThan(trendsTab.frame.midY, app.frame.height * 0.60)
    XCTAssertLessThan(homeTab.frame.midX, trendsTab.frame.midX)
    XCTAssertLessThan(trendsTab.frame.midX, meTab.frame.midX)
    let editorTab = primaryTab("编辑", in:app)
    XCTAssertTrue(editorTab.isHittable)
    XCTAssertLessThan(meTab.frame.midX, editorTab.frame.midX)
    XCTAssertEqual(editorTab.frame.midY, meTab.frame.midY, accuracy:6)
    meTab.tap()
    XCTAssertTrue(app.buttons["我的帖子"].waitForExistence(timeout: 5))
    trendsTab.tap()
    XCTAssertTrue(trend.waitForExistence(timeout: 8))
    XCTAssertTrue(trendsTab.isSelected)
    snap(app, "bottom-trends")
    snap(app, "trends")
    trend.tap()
    XCTAssertTrue(homeTab.isSelected)
    XCTAssertTrue(app.buttons["clear-feed-topic"].waitForExistence(timeout: 6))
    XCTAssertTrue(card.waitForExistence(timeout: 6))
    XCTAssertFalse(app.buttons["post-" + (try XCTUnwrap(other["id"] as? String))].exists)
    snap(app, "bottom-topic")
    if ProcessInfo.processInfo.environment["CATS_DOGS_TRENDS_VISUAL_ONLY"] == "1" { return }
    let like = app.buttons["like-" + photoID]
    let dislike = app.buttons["dislike-" + photoID]
    like.tap()
    let liked = try await readVote(photoID, viewer)
    XCTAssertEqual(liked, 1)
    snap(app, "topic-liked")
    dislike.tap()
    let disliked = try await readVote(photoID, viewer)
    XCTAssertEqual(disliked, -1)
    snap(app, "topic-disliked")
    let movieCard = app.buttons["post-" + movieID]
    for _ in 0..<3 where !movieCard.isHittable { app.scrollViews.firstMatch.swipeUp() }
    movieCard.tap()
    let playVideo = app.buttons["play-video"]
    XCTAssertTrue(playVideo.waitForExistence(timeout: 8))
    playVideo.tap()
    // This two-second fixture collapses to its poster when playback ends.
    // Probe the player's close control immediately, before the next one-second XCTest poll.
    let player = app.buttons["video-player"].firstMatch
    let deadline = ContinuousClock.now.advanced(by: .seconds(8))
    var observed = false
    repeat {
      if player.exists { observed = true; break }
      try await Task.sleep(for: .milliseconds(120))
    } while ContinuousClock.now < deadline
    XCTAssertTrue(observed, "未观察到短片播放控件")
    snap(app, "video")
    let playVoice = app.buttons["play-voice"].firstMatch
    let transcript = app.buttons["voice-transcript-" + (try XCTUnwrap(voice["id"] as? String))]
    for _ in 0..<3 where !transcript.isHittable { app.scrollViews.firstMatch.swipeUp() }
    XCTAssertTrue(playVoice.waitForExistence(timeout: 8))
    XCTAssertTrue(playVoice.label.contains("秒"))
    XCTAssertEqual(transcript.label, "展开文字")
    transcript.tap()
    XCTAssertEqual(transcript.label, "收起文字")
    if ProcessInfo.processInfo.environment["CATS_DOGS_APPLE_TRANSLATION_INSTALLED"] == "1" {
      let showOriginal = app.buttons["查看原文"].firstMatch
      XCTAssertTrue(showOriginal.waitForExistence(timeout: 70))
      snap(app, "voice-translation")
      showOriginal.tap()
      XCTAssertTrue(
        app.staticTexts["The sun is shining today. Let us take a walk by the sea."].exists)
      app.buttons["查看译文"].firstMatch.tap()
    }
    transcript.tap()
    XCTAssertEqual(transcript.label, "展开文字")
    playVoice.tap()
    let playing = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label CONTAINS %@", "停止播放"), object: playVoice)
    XCTAssertEqual(XCTWaiter.wait(for: [playing], timeout: 6), .completed)
    snap(app, "voice")
    navigateBack(in: app)
    let added = try await createFixturePost(
      [
        "requestId": UUID().uuidString, "visibility": "public", "text": "#" + topic + " 新到的一张海边手札。",
      ], token: author)
    let fresh = app.buttons["post-" + (try XCTUnwrap(added["id"] as? String))]
    trendsTab.tap()
    XCTAssertTrue(trend.waitForExistence(timeout: 8))
    trend.tap()
    XCTAssertTrue(homeTab.isSelected)
    XCTAssertTrue(fresh.waitForExistence(timeout: 6))
    let clear = app.buttons["clear-feed-topic"]
    for _ in 0..<3 where !clear.isHittable { app.scrollViews.firstMatch.swipeDown() }
    clear.tap()
    XCTAssertFalse(clear.exists)
    XCTAssertTrue(card.waitForExistence(timeout: 8))
  }
  @MainActor func testGeneratedMediaProhibitedBeforeBilling() async throws {
    try requireCommunityFixtures()
    try XCTSkipUnless(endpoint.host == "127.0.0.1", "仅在独立回环服务验证媒体拦截和计费。")
    continueAfterFailure = false
    let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("community-fixtures")
    let image = try Data(contentsOf: folder.appendingPathComponent("orchard-marked-test.png"))
    var movie = try Data(contentsOf: folder.appendingPathComponent("coast.mp4"))
    let xmp = Data("""
      <x:xmpmeta xmlns:x="adobe:ns:meta/" xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:i="http://iptc.org/std/Iptc4xmpExt/2008-02-29/">
      <r:RDF><r:Description i:DigitalSourceType="http://cv.iptc.org/newscodes/digitalsourcetype/compositeWithTrainedAlgorithmicMedia"/></r:RDF>
      </x:xmpmeta>
      """.utf8)
    var size = UInt32(xmp.count + 8).bigEndian
    withUnsafeBytes(of: &size) { movie.append(contentsOf: $0) }
    movie.append(Data("XMP_".utf8))
    movie.append(xmp)
    let suffix = UUID().uuidString.prefix(10).lowercased()
    let password = "Policy9-" + suffix
    let account = try await call("auth/register", "POST", [
      "email": suffix + "@policy.example", "password": password,
      "name": "原创作者", "deviceClass": peerDeviceClass])
    let token = try XCTUnwrap(account["token"] as? String)
    addTeardownBlock { [self] in
      _ = try await call("me", "DELETE", ["password": password], token: token)
    }
    let before = try await call("posts/quote", "POST", ["kind": "long"], token: token)
    let normal = try coastFixture()
    for (kind, visibility, flagged) in [("image", "private", image), ("video", "public", movie)] {
      let post: [String: Any] = [
        "requestId": UUID().uuidString, "text": "测试混排长文", "visibility": visibility,
        "kind": "long", "articleTitle": "原创测试", "articleLead": "混排媒体", "mediaParagraphs": [1],
        "attachments": [["kind": "image", "dataBase64": normal],
                        ["kind": kind, "dataBase64": flagged.base64EncodedString()]],
      ]
      var request = URLRequest(url: endpoint.appendingPathComponent("posts"))
      request.httpMethod = "POST"
      request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONSerialization.data(withJSONObject: post)
      request.timeoutInterval = 120
      let (data, response) = try await URLSession.shared.data(for: request)
      XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 422)
      let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
      XCTAssertEqual(reply["error"] as? String, "ai_media_prohibited")
      XCTAssertEqual(reply["attachmentIndex"] as? Int, 1)
      let after = try await call("posts/quote", "POST", ["kind": "long"], token: token)
      XCTAssertEqual(after["remaining"] as? Int, before["remaining"] as? Int)
      let mine = try await call("me/posts", "GET", token: token)
      XCTAssertEqual((mine["items"] as? [[String: Any]])?.count, 0)
    }
  }
  @MainActor func testSystemPickerPostsVideoAndOriginalPhoto() async throws {
    try requireCommunityFixtures()
    try XCTSkipUnless(endpoint.host == "127.0.0.1", "仅在独立回环服务中测试图库发布。")
    continueAfterFailure = false
    let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    try XCTSkipUnless(
      FileManager.default.fileExists(
        atPath: documents.appendingPathComponent("community-fixtures/coast.mp4").path),
      "需要已添加到照片图库的社区素材。")
    let suffix = String(UUID().uuidString.prefix(8))
    let email = suffix + "@picker.example"
    let pass = "Media-" + suffix
    let account = try await call(
      "auth/register", "POST",
      ["email": email, "password": pass, "name": "小舟", "deviceClass": peerDeviceClass])
    let author = try XCTUnwrap(account["token"] as? String)
    let readerAccount = try await call(
      "auth/register", "POST",
      ["email": "reader-" + email, "password": pass, "name": "舟畔", "deviceClass": peerDeviceClass])
    let reader = try XCTUnwrap(readerAccount["token"] as? String)
    addTeardownBlock { [self] in
      _ = try await call("me", "DELETE", ["password": pass], token: author)
      _ = try await call("me", "DELETE", ["password": pass], token: reader)
    }
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    let name = app.textFields["auth-email"]
    XCTAssertTrue(name.waitForExistence(timeout: 9))
    name.tap()
    name.typeText(email)
    let pwd = app.secureTextFields["auth-password"]
    pwd.tap()
    pwd.typeText(pass)
    app.buttons["auth-submit"].tap()
    XCTAssertTrue(app.buttons["new-post"].waitForExistence(timeout: 10))
    app.terminate()
    app.launch()
    for isVideo in [true, false] {
      let composer = app.buttons["new-post"]
      XCTAssertTrue(composer.waitForExistence(timeout: 8))
      composer.tap()
      app.buttons["pick-post-media"].tap()
      let label = isVideo ? "视频" : "照片"
      let item = app.images.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
      if !item.waitForExistence(timeout: 3) {
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "System photo picker"
        tree.lifetime = .keepAlways
        add(tree)
      }
      XCTAssertTrue(item.exists)
      let center = item.frame
      app.coordinate(withNormalizedOffset: .zero).withOffset(
        CGVector(dx: center.midX, dy: center.midY)
      ).tap()
      let submit = app.buttons["compose-submit"]
      XCTAssertTrue(submit.waitForExistence(timeout: 8))
      let ready = NSPredicate(format: "enabled == true")
      XCTAssertEqual(
        XCTWaiter.wait(
          for: [XCTNSPredicateExpectation(predicate: ready, object: submit)], timeout: 12),
        .completed)
      if !isVideo {
        XCTAssertTrue(app.staticTexts["editor-media-policy"].exists)
        let preview = app.buttons["editor-preview"]
        if !preview.isHittable { app.swipeUp() }
        preview.tap()
        XCTAssertTrue(app.descendants(matching: .any)["preview-media-policy"].waitForExistence(timeout: 5))
        app.buttons["preview-done"].tap()
        let editor = app.textViews["compose-text"]
        if !editor.isHittable { app.swipeDown() }
        editor.tap()
        editor.typeText("Original note")
        let before = try await call("posts/quote", "POST", ["kind": "standard"], token: author)
        submit.tap()
        let blocked = app.alerts["未发布，含 AI 生成的图片或视频"]
        XCTAssertTrue(blocked.waitForExistence(timeout: 25))
        snap(app, "blocked-media")
        blocked.buttons["返回编辑"].tap()
        XCTAssertFalse(submit.isEnabled)
        let after = try await call("posts/quote", "POST", ["kind": "standard"], token: author)
        XCTAssertEqual(after["remaining"] as? Int, before["remaining"] as? Int)
        app.buttons["关闭"].tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        composer.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 6))
        XCTAssertEqual(editor.value as? String, "Original note")
        XCTAssertFalse(submit.isEnabled)
        let remove = app.buttons["移除第 1 个附件"]
        if !remove.isHittable { app.swipeUp() }
        XCTAssertTrue(app.descendants(matching: .any)["generated-attachment-0"].exists)
        snap(app, "blocked-draft")
        remove.tap()
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 8))
        let rows = try await call("posts", "GET", token: author)
        let saved = try XCTUnwrap((rows["items"] as? [[String: Any]])?.first(where: { $0["text"] as? String == "Original note" }))
        XCTAssertNil(saved["imagePath"] as? String)
        XCTAssertNil(saved["videoPath"] as? String)
        continue
      }
      app.buttons["关闭"].tap()
      try await Task.sleep(for: .milliseconds(550))
      app.terminate()
      app.launch()
      XCTAssertTrue(composer.waitForExistence(timeout: 8))
      composer.tap()
      XCTAssertTrue(app.staticTexts["已选择视频"].waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons["预览已选择的视频"].waitForExistence(timeout: 6))
      snap(app, "video-draft")
      submit.tap()
      let pending = app.alerts["待审核，仅自己可见"]
      // The development service builds its native media inspector on the first video of a cold run.
      XCTAssertTrue(pending.waitForExistence(timeout: 120))
      pending.buttons["完成"].tap()
      XCTAssertTrue(composer.waitForExistence(timeout: 8))
      let page = try await call("posts", "GET", token: author)
      let ownID = try XCTUnwrap((account["user"] as? [String: Any])?["id"] as? String)
      let row = try XCTUnwrap(
        (page["items"] as? [[String: Any]])?.first(where: { $0["authorId"] as? String == ownID }))
      XCTAssertEqual(row["moderationStatus"] as? String, "pending")
      let postID = try XCTUnwrap(row["id"] as? String)
      let otherFeed = try await call("posts", "GET", token: reader)
      let visible = try XCTUnwrap(otherFeed["items"] as? [[String: Any]])
      XCTAssertFalse(visible.contains { $0["id"] as? String == postID })
      XCTAssertNotNil(row["videoPath"] as? String)
    }
  }
  @MainActor func testVoiceFilePublicationAndLanguagePreferences() async throws {
    try requireCommunityFixtures()
    continueAfterFailure = false
    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let sample = docs.appendingPathComponent("community-fixtures/narration.m4a")
    try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path), "需要模拟器 Files 中的配套测试语音。")
    let suffix = String(UUID().uuidString.prefix(8))
    let original = "#OceanLight We watched the waves #Dawn Walk# at sunrise. ＃海边"
    let email = suffix + "@language.example"
    let pass = "Media-" + suffix
    let account = try await call(
      "auth/register", "POST",
      ["email": email, "password": pass, "name": "南舟", "deviceClass": peerDeviceClass])
    let token = try XCTUnwrap(account["token"] as? String)
    addTeardownBlock { [self] in
      _ = try await call("me", "DELETE", ["password": pass], token: token)
    }
    let post = try await call(
      "posts", "POST", ["requestId": suffix, "text": original, "visibility": "public"], token: token
    )
    let id = try XCTUnwrap(post["id"] as? String)
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    let name = app.textFields["auth-email"]
    XCTAssertTrue(name.waitForExistence(timeout: 10))
    name.tap()
    name.typeText(email)
    let pwd = app.secureTextFields["auth-password"]
    pwd.tap()
    pwd.typeText(pass)
    app.buttons["auth-submit"].tap()
    let card = app.buttons["post-" + id]
    XCTAssertTrue(card.waitForExistence(timeout: 10))
    app.terminate()
    app.launch()
    XCTAssertTrue(card.waitForExistence(timeout: 10))
    card.tap()
    let options = app.buttons["translation-options-en"].firstMatch
    XCTAssertTrue(options.waitForExistence(timeout: 10))
    let hasDeviceLanguages = ProcessInfo.processInfo.environment["CATS_DOGS_APPLE_TRANSLATION_INSTALLED"] == "1"
    if hasDeviceLanguages {
      let showOriginal = app.buttons["查看原文"].firstMatch
      XCTAssertTrue(showOriginal.waitForExistence(timeout: 75))
      let preservedTopic = app.staticTexts.matching(
        NSPredicate(format: "label BEGINSWITH %@ AND label != %@", "#OceanLight ", original)
      ).firstMatch
      XCTAssertTrue(preservedTopic.exists)
      XCTAssertTrue(preservedTopic.label.contains("#Dawn Walk#"))
      XCTAssertTrue(preservedTopic.label.contains("＃海边"))
      snap(app, "translation")
      showOriginal.tap()
      XCTAssertTrue(app.staticTexts[original].exists)
      app.buttons["查看译文"].firstMatch.tap()
    }
    options.tap()
    app.buttons["总是显示此语言的原文"].tap()
    XCTAssertTrue(app.staticTexts[original].waitForExistence(timeout: 5))
    let mic = app.buttons["voice-record"]
    XCTAssertTrue(mic.waitForExistence(timeout: 5))
    let micFrame = mic.frame
    app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: micFrame.midX, dy: micFrame.midY)).press(forDuration: 1)
    let select = app.buttons["选择已有录音"]
    XCTAssertTrue(select.waitForExistence(timeout: 4))
    select.tap()
    let sampleRow = app.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH %@", "catsdogs旁白")
    ).firstMatch
    if !sampleRow.waitForExistence(timeout: 2) {
      let browse = app.buttons["浏览"].firstMatch
      if browse.exists { browse.tap() }
      let local = app.descendants(matching: .any).matching(
        NSPredicate(format: "label IN %@", ["在我的 iPhone 上", "我的 iPhone", "On My iPhone"])
      ).firstMatch
      if local.waitForExistence(timeout: 2) { local.tap() }
    }
    if !sampleRow.waitForExistence(timeout: 3) {
      let tree = XCTAttachment(string: app.debugDescription)
      tree.name = "Files picker"
      tree.lifetime = .keepAlways
      add(tree)
    }
    XCTAssertTrue(sampleRow.exists)
    sampleRow.tap()
    let remove = app.buttons["移除语音"]
    XCTAssertTrue(remove.waitForExistence(timeout: 12))
    let message = app.descendants(matching: .any)["comment-text"].firstMatch
    if ProcessInfo.processInfo.environment["CATS_DOGS_DEVICE_SPEECH_READY"] == "1" {
      let words = NSPredicate(format: "value CONTAINS[c] 'sun' OR value CONTAINS[c] 'sea'")
      XCTAssertEqual(
        XCTWaiter.wait(
          for: [XCTNSPredicateExpectation(predicate: words, object: message)], timeout: 76),
        .completed)
      snap(app, "transcription")
    } else {
      let dismiss = app.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["保留原音", "好"])).firstMatch
      if dismiss.waitForExistence(timeout: 6) { dismiss.tap() }
      message.tap()
      message.typeText("海边朗读 " + suffix)
    }
    snap(app, "voice-draft")
    app.buttons["comment-submit"].tap()
    XCTAssertTrue(app.staticTexts["评论待审核，仅自己可见"].waitForExistence(timeout:120))
    let page = try await call("posts/" + id + "/comments", "GET", token: token)
    let saved = try XCTUnwrap((page["items"] as? [[String: Any]])?.first)
    let path = try XCTUnwrap(saved["audioPath"] as? String)
    let remote = try XCTUnwrap(URL(string: path, relativeTo: endpoint))
    var request = URLRequest(url: remote)
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    let (audio, response) = try await URLSession.shared.data(for: request)
    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    let originalAudio = try AVAudioPlayer(contentsOf: sample)
    let publishedAudio = try AVAudioPlayer(data: audio)
    XCTAssertEqual(publishedAudio.numberOfChannels, originalAudio.numberOfChannels)
    XCTAssertEqual(publishedAudio.duration, originalAudio.duration, accuracy: 0.10)
    app.tabBars.buttons["我"].tap()
    let settings = app.buttons["open-settings"]
    for _ in 0..<4 where !settings.isHittable { app.swipeUp() }
    settings.tap(); app.buttons["open-ai-settings"].tap()
    let restore = app.buttons["restore-translation-en"]
    for _ in 0..<3 where !restore.exists { app.swipeUp() }
    XCTAssertTrue(restore.waitForExistence(timeout: 6))
    let automatic = app.switches["automatic-translation"]
    automatic.tap()
    XCTAssertEqual(
      XCTWaiter.wait(
        for: [
          XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == '0'"), object: automatic)
        ], timeout: 3), .completed)
    let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.75))
    let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.64))
    from.press(forDuration: 0.15, thenDragTo: to)
    snap(app, "language-settings")
    let secondEmail = "other-" + email
    let second = try await call(
      "auth/register", "POST",
      ["email": secondEmail, "password": pass, "name": "蓝桥", "deviceClass": peerDeviceClass])
    let secondToken = try XCTUnwrap(second["token"] as? String)
    addTeardownBlock { [self] in
      _ = try await call("me", "DELETE", ["password": pass], token: secondToken)
    }
    for (current, next) in [(email, secondEmail), (secondEmail, email)] {
      let session = try await call(
        "auth/login", "POST", ["email": current, "password": pass, "deviceClass": "phone"])
      _ = try await call(
        "auth/logout", "POST", [:], token: try XCTUnwrap(session["token"] as? String))
      app.terminate()
      app.launch()
      XCTAssertTrue(name.waitForExistence(timeout: 8))
      name.tap()
      name.typeText(next)
      pwd.tap()
      pwd.typeText(pass)
      app.buttons["auth-submit"].tap()
      XCTAssertTrue(app.tabBars.buttons["我"].waitForExistence(timeout: 8))
      app.terminate()
      app.launch()
      app.tabBars.buttons["我"].tap()
      for _ in 0..<4 where !settings.isHittable { app.swipeUp() }
      settings.tap(); app.buttons["open-ai-settings"].tap()
      XCTAssertTrue(automatic.waitForExistence(timeout: 6))
      XCTAssertEqual(automatic.value as? String, next == email ? "0" : "1")
      XCTAssertEqual(restore.exists, next == email)
    }
    restore.tap()
    XCTAssertFalse(restore.exists)
    app.tabBars.buttons["首页"].tap()
    XCTAssertTrue(card.waitForExistence(timeout: 8))
    card.tap()
    XCTAssertTrue(app.staticTexts[original].waitForExistence(timeout: 5))
    let manual = app.buttons["翻译"].firstMatch
    XCTAssertTrue(manual.exists)
    if hasDeviceLanguages {
      manual.tap()
      XCTAssertTrue(app.buttons["查看原文"].firstMatch.waitForExistence(timeout: 70))
      snap(app, "manual-translation")
    }
  }
  @MainActor func testMediaWithoutSourceDeclarationAndRepost() async throws {
    try requireCommunityFixtures()
    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let videoURL = docs.appendingPathComponent("community-fixtures/coast.mp4")
    try XCTSkipUnless(FileManager.default.fileExists(atPath: videoURL.path), "需要不含 AI 来源声明的测试素材。")
    continueAfterFailure = false
    let suffix = String(UUID().uuidString.prefix(8))
    let pass = "Local-" + suffix
    let email = suffix + "@vision.example"
    let account = try await call(
      "auth/register", "POST",
      ["email": email, "password": pass, "name": "图像手记", "deviceClass": peerDeviceClass])
    let token = try XCTUnwrap(account["token"] as? String)
    addTeardownBlock { [self] in
      _ = try await call("me", "DELETE", ["password": pass], token: token)
    }
    let image = try coastFixture()
    let normal = try await call(
      "posts", "POST",
      [
        "requestId": UUID().uuidString, "text": "光影习作", "visibility": "public",
        "imageBase64": image,
      ], token: token)
    XCTAssertNil(normal["aiLabel"] as? String)
    let movie = try await call(
      "posts", "POST",
      [
        "requestId": UUID().uuidString, "text": "海岸 · 短片", "visibility": "public",
        "videoBase64": try Data(contentsOf: videoURL).base64EncodedString(),
      ], token: token)
    let movieID = try XCTUnwrap(movie["id"] as? String)
    try await awaitPublished(movieID, author: token)
    XCTAssertNil(movie["aiLabel"] as? String)
    let shared = try await call(
      "posts/" + movieID + "/repost", "POST", ["requestId": UUID().uuidString], token: token)
    let id = try XCTUnwrap(shared["id"] as? String)
    XCTAssertNil(shared["aiLabel"] as? String)
    let app = XCUIApplication()
    app.launchEnvironment["CATS_DOGS_API_URL"] = endpoint.absoluteString
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    let emailField = app.textFields["auth-email"]
    XCTAssertTrue(emailField.waitForExistence(timeout: 10))
    emailField.tap()
    emailField.typeText(email)
    let pwd = app.secureTextFields["auth-password"]
    pwd.tap()
    pwd.typeText(pass)
    app.buttons["auth-submit"].tap()
    let card = app.buttons["post-" + id]
    XCTAssertTrue(card.waitForExistence(timeout: 12))
    app.terminate()
    app.launch()
    XCTAssertTrue(card.waitForExistence(timeout: 8))
    XCTAssertFalse(card.label.contains("AI 生成"))
    card.tap()
    XCTAssertTrue(app.navigationBars["帖子详情"].waitForExistence(timeout:6))
    XCTAssertFalse(app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@", "含 AI 生成内容")).firstMatch.exists)
    snap(app, "media-without-source")
  }
  private func requireCommunityFixtures() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["CATS_DOGS_COMMUNITY_QA"] == "1", "通过独立社区测试服务及配套的模拟器素材执行。")
  }
  private func readVote(_ id: String, _ token: String) async throws -> Int? {
    let post = try await call("posts/" + id, "GET", token: token)
    return post["myReaction"] as? Int
  }
  @MainActor private func snap(_ app: XCUIApplication, _ name: String) {
    let a = XCTAttachment(screenshot: app.screenshot())
    a.name = "community-" + name
    a.lifetime = .keepAlways
    add(a)
  }
}
