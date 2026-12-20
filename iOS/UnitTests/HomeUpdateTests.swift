import XCTest
@testable import CatsAndDogs

final class HomeUpdateTests: XCTestCase {
  private func item(_ id: String, _ time: Double = 123, name: String = "青柚") -> HomeUpdate {
    HomeUpdate(id: id, authorName: name, createdAt: time)
  }

  func testBaselineNewFollowAndReplayedSnapshots() {
    var ledger = HomeUpdateLedger()
    let old = item("9"), first = item("10"), second = item("11")
    XCTAssertEqual(ledger.accept(newest: old.position, candidates: []), [])
    XCTAssertEqual(ledger.accept(newest: old.position, candidates: [old]), [])
    let rows = [second, first, first, old]
    XCTAssertEqual(ledger.accept(newest: second.position, candidates: rows), [second, first])
    XCTAssertEqual(ledger.accept(newest: second.position, candidates: rows), [second, first])
    ledger.opened(first.position)
    XCTAssertEqual(ledger.accept(newest: second.position, candidates: rows), [second])
    ledger.opened(second.position)
    XCTAssertEqual(ledger.accept(newest: second.position, candidates: rows), [])
  }

  func testEmptyBaselineAndNewestItemOutsideFirstPage() {
    var ledger = HomeUpdateLedger()
    XCTAssertTrue(ledger.accept(newest: nil, candidates: []).isEmpty)
    let fresh = item("12", 200)
    XCTAssertEqual(ledger.accept(newest: item("99", 299).position, candidates: [fresh]), [fresh])
    XCTAssertEqual(ledger.accept(newest: item("101", 300).position, candidates: [fresh]), [fresh])
  }

  func testOpenedFromSearchBeforeGeneralFeedCompletes() {
    var ledger = HomeUpdateLedger()
    let prior = item("1"), seen = item("3"), unseen = item("2")
    XCTAssertTrue(ledger.accept(newest: prior.position, candidates: [prior]).isEmpty)
    ledger.opened(seen.position)
    XCTAssertTrue(ledger.accept(newest: prior.position, candidates: [prior]).isEmpty)
    XCTAssertEqual(ledger.accept(newest: seen.position, candidates: [seen, unseen, prior]), [unseen])
  }

  func testRevokedThenRestoredAndUpdatedName() {
    var ledger = HomeUpdateLedger()
    let new = item("11", 200)
    _ = ledger.accept(newest: item("10").position, candidates: [])
    _ = ledger.accept(newest: new.position, candidates: [new])
    let renamed = item("11", 200, name: "小猫")
    XCTAssertEqual(ledger.accept(newest: new.position, candidates: [renamed]), [renamed])
    XCTAssertEqual(ledger.accept(newest: item("10").position, candidates: []), [])
    XCTAssertTrue(ledger.pending.isEmpty)
    XCTAssertEqual(ledger.accept(newest: new.position, candidates: [renamed]), [])
  }

  func testNoFirstRunFloodOrMalformedPaths() {
    var ledger = HomeUpdateLedger()
    let baseline = item("1234567890123456", 301.25)
    XCTAssertTrue(ledger.accept(newest: baseline.position, candidates: [baseline]).isEmpty)
    XCTAssertTrue(ledger.accept(newest: baseline.position, candidates: [item("../me", 999), item("", 400)]).isEmpty)
    let posted = item("1234567890123457", 301.25)
    XCTAssertEqual(ledger.accept(newest: posted.position, candidates: [posted]), [posted])
    let lateClock = item("1234567890123455", 301.26)
    XCTAssertEqual(ledger.accept(newest: lateClock.position, candidates: [posted, lateClock]), [lateClock, posted])
  }

  func testRestorePerAccountAndServerWithoutSavingNames() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    var inbox = HomeUpdateInbox()
    let headline = item("111", 222, name: "private-name")
    let more = item("222", 333)
    inbox.bind(namespace: "first", account: "reader", directory: dir)
    _ = inbox.accept(newest: nil, candidates: [])
    XCTAssertEqual(inbox.accept(newest: headline.position, candidates: [headline]), [headline])
    let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    let data = try Data(contentsOf: XCTUnwrap(files.first))
    XCTAssertNil(data.range(of: Data("private-name".utf8)))
    inbox = HomeUpdateInbox()
    for (server, account) in [("first","visitor"), ("second","reader")] {
      inbox.bind(namespace: server, account: account, directory: dir)
      XCTAssertEqual(inbox.accept(newest: headline.position, candidates: [headline]), [])
    }
    inbox.bind(namespace: "first", account: "reader", directory: dir)
    XCTAssertEqual(inbox.accept(newest: more.position, candidates: [more, headline]), [more, headline])
    inbox.opened(headline.position)
    inbox = HomeUpdateInbox()
    inbox.bind(namespace: "first", account: "reader", directory: dir)
    XCTAssertEqual(inbox.accept(newest: more.position, candidates: [more, headline]), [more])
    inbox.erase()
    inbox.bind(namespace: "first", account: "reader", directory: dir)
    XCTAssertTrue(inbox.accept(newest: more.position, candidates: [more, headline]).isEmpty)
  }
  func testStackShowsEachAuthorOnceAndPreservesOrder() throws {
    let rows = [("52","a","青"),("51","a","青柚"),("50","b","青"),
                ("49","c","三"),("48","d","四")].map { id, authorID, name in
      HomeUpdate(id: id, authorName: name, createdAt: 150, authorId: authorID)
    }
    XCTAssertEqual(HomeUpdate.avatars(for: rows).map(\.id), ["52","50","49"])
    let old = try JSONDecoder().decode(HomeUpdate.self,
      from: Data(#"{"id":"7","authorName":"橘子","createdAt":23}"#.utf8))
    XCTAssertNil(old.authorId)
    XCTAssertEqual(HomeUpdate.avatars(for: [old, old]).count, 1)
    XCTAssertTrue(HomeUpdate.avatars(for: []).isEmpty)
  }

  func testDismissalKeepsConcurrentPublicationAndSurvivesRelaunch() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var inbox = HomeUpdateInbox()
    inbox.bind(namespace: "room", account: "tester", directory: directory)
    let fresh = item("13"), rows = [item("12"),item("11"),item("10")]
    _ = inbox.accept(newest: item("9").position, candidates: [])
    let batch = inbox.accept(newest: rows[0].position, candidates: rows)
    let arrived = [fresh] + rows
    _ = inbox.accept(newest: fresh.position, candidates: arrived)
    inbox.dismiss(Set(batch.map(\.id)))
    inbox = HomeUpdateInbox()
    inbox.bind(namespace: "room", account: "tester", directory: directory)
    XCTAssertEqual(inbox.accept(newest: fresh.position, candidates: arrived), [fresh])
  }
  func testFastAndHeldPullsNeverDoubleRefresh() {
    var cycle = HomePullCycle()
    cycle.begin()
    XCTAssertNil(cycle.end(overscroll: 40))
    cycle.begin()
    let released = cycle.end(overscroll: 125)
    XCTAssertNotNil(released)
    XCTAssertTrue(cycle.claim(released: released, now: 10))
    XCTAssertFalse(cycle.claim(now: 10.1))
    cycle.begin()
    XCTAssertTrue(cycle.claim(now: 10.2))
    XCTAssertNil(cycle.end(overscroll: 200))
    cycle.begin()
    let raced = cycle.end(overscroll: 150)
    XCTAssertTrue(cycle.claim(now: 11))
    XCTAssertFalse(cycle.claim(released: raced, now: 11.2))
    cycle.begin()
    let cancelled = cycle.end(overscroll: 140)
    cycle.begin()
    XCTAssertFalse(cycle.claim(released: cancelled, now: 11.4))
    XCTAssertTrue(cycle.claim(now: 11.5))
  }
}
