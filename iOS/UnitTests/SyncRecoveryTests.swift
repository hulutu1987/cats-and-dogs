import XCTest
@testable import CatsAndDogs

final class SyncRecoveryTests: XCTestCase {
    func testTransportDropHasOneBoundedRetryPerWindow() {
        let now = ContinuousClock.now
        var recovery = EventStreamRecovery()
        XCTAssertTrue(recovery.retry(URLError(.networkConnectionLost), at: now))
        XCTAssertFalse(recovery.retry(URLError(.timedOut), at: now + .seconds(1)))
        XCTAssertFalse(recovery.retry(URLError(.networkConnectionLost), at: now + .milliseconds(9999)))
        XCTAssertTrue(recovery.retry(URLError(.timedOut), at: now + .seconds(10)))
    }

    func testOfflineAndAuthorizationErrorsRemainVisible() {
        var recovery = EventStreamRecovery()
        for code: URLError.Code in [.notConnectedToInternet, .cancelled, .userAuthenticationRequired,
                                    .serverCertificateUntrusted, .badServerResponse] {
            XCTAssertFalse(recovery.retry(URLError(code)))
        }
        XCTAssertFalse(recovery.retry(CancellationError()))
        XCTAssertFalse(recovery.retry(Issue(message: "权限已撤销")))
        XCTAssertTrue(recovery.retry(URLError(.networkConnectionLost)))
    }

    func testReconnectRejectsPartialOrMalformedInitialEvents() {
        XCTAssertTrue(EventStreamRecovery.isRootSnapshot(#"{"path":"/","data":{"42":{"op":"profile","avatar":"dog_10"}}}"#))
        XCTAssertTrue(EventStreamRecovery.isRootSnapshot(#"{"path":"/","data":null}"#))
        XCTAssertFalse(EventStreamRecovery.isRootSnapshot(#"{"path":"/42","data":{"avatar":"dog_10"}}"#))
        XCTAssertFalse(EventStreamRecovery.isRootSnapshot(#"{"path":"/","data":{},"patch":true}"#))
        XCTAssertFalse(EventStreamRecovery.isRootSnapshot(#"{"path":"/"}"#))
        XCTAssertFalse(EventStreamRecovery.isRootSnapshot(#"{"path":"/","data":123}"#))
        XCTAssertFalse(EventStreamRecovery.isRootSnapshot("{"))
    }

    func testWindowUsesMonotonicElapsedTimeFromDatabase() throws {
        var clock = DatabaseClock()
        let start = ContinuousClock.now
        XCTAssertNil(clock.milliseconds(at: start))
        XCTAssertFalse(clock.observe(nil, at: start))
        XCTAssertFalse(clock.observe("not an HTTP date", at: start))
        XCTAssertTrue(clock.observe("Sat, 19 Dec 2026 11:09:59 GMT", at: start))
        XCTAssertEqual(try XCTUnwrap(clock.milliseconds(at: start + .milliseconds(999))) % 600_000, 599_999)
        XCTAssertEqual(try XCTUnwrap(clock.milliseconds(at: start + .seconds(1))) % 600_000, 0)
        let later = start + .seconds(2)
        let current = clock.milliseconds(at: later)
        clock.observe("Sat, 19 Dec 2026 11:09:55 GMT", at: later)
        XCTAssertEqual(clock.milliseconds(at: later), current)
        XCTAssertNil(clock.milliseconds(at: start + .seconds(900)))
        XCTAssertTrue(clock.observe("Sat, 19 Dec 2026 11:25:00 GMT", at: start + .seconds(901)))
        XCTAssertEqual(try XCTUnwrap(clock.milliseconds(at: start + .seconds(901))) % 600_000, 300_000)
    }

    func testOnlyAcceptsCalibratedServerWindow() throws {
        let bytes = Data(#"{"serverTime":1800000001,"clockSource":"server","updatedAt":1800000000,"nextRefreshAt":1800000600}"#.utf8)
        var result = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertTrue(DatabaseClock.validBoard(result, at: 1_800_000_001_429))
        XCTAssertFalse(DatabaseClock.validBoard(result, at: 1_800_000_601_429))
        result["clockSource"] = "fallback"
        XCTAssertFalse(DatabaseClock.validBoard(result, at: 1_800_000_001_429))
        result["clockSource"] = "server"
        result["nextRefreshAt"] = NSNumber(value: 1_800_000_603)
        XCTAssertFalse(DatabaseClock.validBoard(result, at: 1_800_000_001_429))
    }

    func testBackgroundAndFastReentryRejectOldConnections() {
        var state = SubscriptionState()
        let first = state.id
        XCTAssertTrue(state.accepts(first))
        state.reset(paused: true)
        let suspended = state.id
        XCTAssertFalse(state.accepts(first))
        XCTAssertFalse(state.accepts(suspended))
        state.reset(paused: false)
        XCTAssertFalse(state.accepts(first))
        XCTAssertFalse(state.accepts(suspended))
        XCTAssertTrue(state.accepts(state.id))
        let resumed = state.id
        state.reset(paused: true)
        state.reset(paused: false)
        XCTAssertFalse(state.accepts(resumed))
        XCTAssertTrue(state.accepts(state.id))
    }
}
