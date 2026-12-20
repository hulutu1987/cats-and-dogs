import SwiftUI
import XCTest
@testable import CatsAndDogs

final class VoiceCommentTests: XCTestCase {
  private func silentWAV() -> Data {
    // One channel of 16-bit PCM, 8 kHz, 1.75 seconds.
    let length: UInt32 = 28_000
    var data = Data("RIFF".utf8)
    func append(_ value: UInt32) {
      withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    append(36 + length)
    data.append(contentsOf: "WAVEfmt ".utf8)
    append(16)
    append(0x00010001)
    append(8_000)
    append(16_000)
    append(0x00100002)
    data.append(contentsOf: "data".utf8)
    append(length)
    data.append(Data(count: Int(length)))
    return data
  }

  func testDurationAndWidths() {
    for unknown in [nil, 0, -1, Double.infinity, .nan, .greatestFiniteMagnitude] as [Double?] {
      XCTAssertNil(VoiceTiming.seconds(unknown))
    }
    XCTAssertEqual(VoiceTiming.seconds(0.05), 1)
    XCTAssertEqual(VoiceTiming.seconds(8.49), 8)
    XCTAssertEqual(VoiceTiming.seconds(8.5), 9)
    XCTAssertEqual(VoiceTiming.width(nil), 112)
    XCTAssertEqual(VoiceTiming.width(9), 130)
    XCTAssertEqual(VoiceTiming.width(46), 204)
    XCTAssertEqual(VoiceTiming.width(90), 236)
    XCTAssertEqual(VoiceTiming.measure(silentWAV()), 2)
    XCTAssertNil(VoiceTiming.measure(Data("not audio".utf8)))
  }

  @MainActor func testMissingDurationIsSharedAndCleared() async {
    let cache = VoiceDurationCache()
    let data = silentWAV()
    var reads = 0
    let read = { @MainActor () async -> Data in
      reads += 1
      await Task.yield()
      return data
    }
    async let first = cache.read("clip", fetch: read)
    async let second = cache.read("clip", fetch: read)
    let both = await [first, second]
    XCTAssertEqual(both, [2, 2])
    let hit = await cache.read("clip", fetch: read)
    XCTAssertEqual(hit, 2)
    XCTAssertEqual(reads, 1)
    cache.clear()
    let retry = await cache.read("clip", fetch: read)
    XCTAssertEqual(retry, 2)
    XCTAssertEqual(reads, 2)
  }

  @MainActor func testInvalidOrSupersededReadDoesNotPoisonCache() async {
    let cache = VoiceDurationCache()
    let data = silentWAV()
    let broken = await cache.read("clip") { Data() }
    XCTAssertNil(broken)
    let superseded = await cache.read("clip") {
      cache.clear()
      return data
    }
    XCTAssertNil(superseded)
    let measured = await cache.read("clip") { data }
    XCTAssertEqual(measured, 2)
  }

  @MainActor func testVoiceBarRemainsStableOnPlayAndFitsNarrowComments() {
    for size in [DynamicTypeSize.large, .accessibility5] {
      for seconds in [nil, 2, 9, 60] as [Int?] {
        var idle: CGSize?
        for (playing, loading) in [(false, false), (true, false), (false, true)] {
          let root = VoiceBar(seconds: seconds, playing: playing, loading: loading)
            .dynamicTypeSize(size).environment(\.colorScheme, size.isAccessibilitySize ? .dark : .light)
          let view = UIHostingController(rootView: root)
          let bounds = view.sizeThatFits(in: CGSize(width: 190, height: 130))
          XCTAssertLessThanOrEqual(bounds.width, 190)
          XCTAssertGreaterThanOrEqual(bounds.height, 44)
          if let idle { XCTAssertEqual(idle, bounds) } else { idle = bounds }
        }
      }
    }
  }
}
