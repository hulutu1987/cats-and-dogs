import Foundation

/// HTTP Date is measured by the database. Once anchored, advancing this clock
/// never consults the phone's time zone, wall clock or locale.
struct DatabaseClock {
  private var base: Date?
  private var received = ContinuousClock.now

  @discardableResult
  mutating func observe(_ header: String?, at instant: ContinuousClock.Instant = .now) -> Bool {
    guard let header, !header.isEmpty else { return false }
    let parser = DateFormatter()
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.calendar = Calendar(identifier: .gregorian)
    parser.timeZone = TimeZone(secondsFromGMT: 0)
    parser.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
    parser.isLenient = false
    guard let stamp = parser.date(from: header), (1_700_000_000...4_102_444_800).contains(stamp.timeIntervalSince1970) else { return false }
    // A slow, older HTTP response must not move the active ranking window backwards.
    if let current = milliseconds(at: instant), Int64(stamp.timeIntervalSince1970 * 1000) < current { return true }
    base = stamp
    received = instant
    return true
  }

  static func validBoard(_ body: [String: Any], at milliseconds: Int64) -> Bool {
    let start = milliseconds / 600_000 * 600
    return milliseconds > 0 && body["clockSource"] as? String == "server"
      && body["serverTime"] as? Int64 == milliseconds / 1000
      && body["updatedAt"] as? Int64 == start
      && body["nextRefreshAt"] as? Int64 == start + 600
  }

  func milliseconds(at instant: ContinuousClock.Instant = .now) -> Int64? {
    guard let base else { return nil }
    let elapsed = received.duration(to: instant)
    guard elapsed >= .zero, elapsed < .seconds(900) else { return nil }
    let parts = elapsed.components
    return Int64(base.timeIntervalSince1970 * 1000) + parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
  }
}

/// Separates a foreground reconnect from an older subscription in the same account.
struct SubscriptionState {
  private(set) var paused = false
  private(set) var id = UUID()

  mutating func reset(paused: Bool) {
    self.paused = paused
    id = UUID()
  }
  func accepts(_ ticket: UUID) -> Bool { !paused && ticket == id }
}
