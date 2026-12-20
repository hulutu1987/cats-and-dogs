import XCTest
@testable import CatsAndDogs

final class SocialTests: XCTestCase {
  func testAffinityInvalidationCoversActivityWithoutTriggeringReadLoops() {
    let mutations = [
      ("PUT", "posts/1/view"), ("PUT", "posts/1/reaction"),
      ("PUT", "posts/1/comments/2/reaction"), ("POST", "posts"),
      ("POST", "posts/1/comments"), ("POST", "posts/1/repost"),
      ("PATCH", "posts/1"), ("DELETE", "posts/1/comments/2"),
      ("POST", "blocks"), ("DELETE", "blocks/45")
    ]
    for (method, path) in mutations {
      XCTAssertTrue(AffinityMutation.matches(path, method), path)
    }
    for (method, path) in [("GET", "me"), ("PATCH", "me"), ("GET", "posts"),
                           ("GET", "posts/1/comments"), ("POST", "posts/quote"),
                           ("POST", "posts/1/share-link"), ("PUT", "users/2/follow")] {
      XCTAssertFalse(AffinityMutation.matches(path, method), path)
    }
  }

  func testAffinitySnapshotCannotReplaceProfileOrCrossAccounts() throws {
    func response(_ id: String, revision: Int, cat: Int, dog: Int) throws -> Person {
      let data = Data("""
        {"id":"\(id)","name":"作者","bio":"","revision":\(revision),
         "petAffinity":{"cat":\(cat),"dog":\(dog),"samples":8,"camp":"dog"}}
        """.utf8)
      return try JSONDecoder().decode(Person.self, from: data)
    }
    var person = try response("a", revision: 9, cat: 25, dog: 75)
    person.avatar = "cat_10"
    XCTAssertFalse(person.updateAffinity(from: try response("b", revision: 12, cat: 0, dog: 100)))
    XCTAssertFalse(person.updateAffinity(from: try response("a", revision: 8, cat: 0, dog: 100)))
    XCTAssertFalse(person.updateAffinity(from: try response("a", revision: 10, cat: 12, dog: 100)))
    XCTAssertEqual(person.petAffinity?.cat, 25)
    let snapshot = try response("a", revision: 10, cat: 0, dog: 100)
    XCTAssertTrue(person.updateAffinity(from: snapshot))
    XCTAssertEqual(person.petAffinity?.cat, 0)
    XCTAssertEqual(person.avatar, "cat_10")
    XCTAssertFalse(person.updateAffinity(from: snapshot))
  }

  func testStartupRetriesOnlyTransientTransportErrorsAndStops() {
    XCTAssertTrue(RevisionWait.retryStartup(URLError(.networkConnectionLost), attempt: 0))
    XCTAssertTrue(RevisionWait.retryStartup(URLError(.timedOut), attempt: 1))
    XCTAssertFalse(RevisionWait.retryStartup(URLError(.notConnectedToInternet), attempt: 2))
    XCTAssertFalse(RevisionWait.retryStartup(URLError(.userAuthenticationRequired), attempt: 0))
    XCTAssertFalse(RevisionWait.retryStartup(URLError(.serverCertificateUntrusted), attempt: 0))
    XCTAssertFalse(RevisionWait.retryStartup(CancellationError(), attempt: 0))
  }
  func testRevisionWaitUsesKnownVersionAndServerTimeout() {
    XCTAssertEqual(RevisionWait.query(after: 0), [
      URLQueryItem(name: "since", value: "0"), URLQueryItem(name: "wait", value: "8")
    ])
    XCTAssertEqual(RevisionWait.query(after: 237).first?.value, "237")
    XCTAssertEqual(RevisionWait.heartbeatDelay(elapsed: .seconds(8)), .zero)
    XCTAssertEqual(RevisionWait.heartbeatDelay(elapsed: .milliseconds(20)), .milliseconds(580))
  }

  func testRevisionFallbackAndBoundedRetry() {
    XCTAssertEqual(RevisionWait.fallback(for: 422), .seconds(60))
    XCTAssertEqual(RevisionWait.fallback(for: 503), .seconds(10))
    XCTAssertNil(RevisionWait.fallback(for: 401))
    XCTAssertNil(RevisionWait.fallback(for: 403))
    XCTAssertEqual(RevisionWait.retryDelay(attempt: 0), .milliseconds(250))
    XCTAssertEqual(RevisionWait.retryDelay(attempt: 1), .milliseconds(500))
    XCTAssertEqual(RevisionWait.retryDelay(attempt: 999), .seconds(8))
  }

  @MainActor func testReactionReceiptCannotSkipRemoteChangeOrAdvanceProfile() {
    let store = Store()
    store.revision = 41
    store.acceptReaction(base: 42, result: 43)
    XCTAssertEqual(store.liveRevision, 41)
    store.acceptReaction(base: 41, result: 42)
    store.acceptReaction(base: 42, result: 43)
    XCTAssertEqual(store.liveRevision, 43)
    XCTAssertEqual(store.revision, 41)
    store.feedPath = [.discussion("123")]
    XCTAssertEqual(store.liveRevision, 43)
    store.feedPath = [.author("4", "123")]
    XCTAssertEqual(store.liveRevision, 41)
    store.tab = .me
    XCTAssertEqual(store.liveRevision, 41)
    store.revision = 45
    store.tab = .feed
    store.feedPath = []
    XCTAssertEqual(store.liveRevision, 45)
  }

  func testFullDirectoryUsesPinyinAndStableNumericIDs() {
    let names = [("11", "赵小雨"), ("2", "Alice"), ("9", "陈晨"), ("10", "Álice"), ("5", "7号")]
    let rows = IndexedConnection.sort(names.map {
      Connection(id: $0.0, name: $0.1, bio: "", isFollowing: true, followsMe: false)
    })
    XCTAssertEqual(rows.map(\.letter), ["A", "A", "C", "Z", "#"])
    XCTAssertEqual(rows.map(\.id), ["2", "10", "9", "11", "5"])
    for query in ["ZXY", "赵小", "zhao xiaoyu", "11"] {
      XCTAssertEqual(rows.filter { $0.matches(query) }.map(\.id), ["11"])
    }
    XCTAssertEqual(rows.filter { $0.matches("ALICE") }.count, 2)
    XCTAssertEqual(rows.filter { $0.matches("  ") }.count, names.count)
  }

  func testTrendMinutePaddingAtHourAndMidnight() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 3 * 3600))
    XCTAssertEqual(TrendSnapshot.clock(1797516000, calendar: calendar), "17:00")
    XCTAssertEqual(TrendSnapshot.clock(1797516180, calendar: calendar), "17:03")
    XCTAssertEqual(TrendSnapshot.clock(1797516000 + 7 * 3600, calendar: calendar), "00:00")
  }

  func testTrendUsesIndependentServerScoresAndClock() throws {
    let data = Data(#"{"items":[{"topic":"A","postCount":4,"score":10}],"cats":[{"topic":"B","postCount":2,"score":6.5}],"dogs":[{"topic":"C","postCount":2,"score":7}],"updatedAt":1200,"nextRefreshAt":1800,"serverTime":1768}"#.utf8)
    let snapshot = try JSONDecoder().decode(TrendSnapshot.self, from: data)
    XCTAssertEqual(snapshot.refreshDelay, 32)
    XCTAssertEqual(snapshot.entries(for: .all).first?.topic, "A")
    XCTAssertEqual(snapshot.entries(for: .cats).first?.topic, "B")
    XCTAssertEqual(snapshot.entries(for: .cats).first?.score, 6.5)
    XCTAssertEqual(snapshot.entries(for: .dogs).first?.topic, "C")
    let old = try JSONDecoder().decode(TrendSnapshot.self, from: Data(#"{"items":[]}"#.utf8))
    XCTAssertEqual(old.refreshDelay, 600)
    XCTAssertEqual(old.entries(for: .cats).count, 0)
  }

  func testRepostDecodesSourceAndCoverSeparatelyFromSharer() throws {
    let data = Data(#"{"id":"22","authorId":"2","authorName":"分享者","commentary":"喜欢","visibility":"public","originalId":"5","originalAuthorId":"4","originalAuthorName":"作者","originalCreatedAt":90,"createdAt":110,"likes":0,"dislikes":0,"myReaction":0,"commentCount":0,"text":"原文","attachments":[{"id":"1","kind":"video","path":"movie","thumbnailPath":"poster"}]}"#.utf8)
    let item = try JSONDecoder().decode(Post.self, from: data)
    XCTAssertEqual(item.originalAuthorName, "作者")
    XCTAssertEqual(item.authorName, "分享者")
    XCTAssertEqual(item.commentary, "喜欢")
    XCTAssertEqual(item.originalCreatedAt, 90)
    XCTAssertEqual(item.displayMedia.first?.thumbnailPath, "poster")
  }
}
