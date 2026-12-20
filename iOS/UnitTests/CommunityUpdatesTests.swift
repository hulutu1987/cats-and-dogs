import SwiftUI
import XCTest
@testable import CatsAndDogs

final class CommunityUpdatesTests: XCTestCase {
  @MainActor func testCommentButtonsKeepCompactHitAreasWithLargeText() {
    for size in [DynamicTypeSize.large, .accessibility5] {
      let row = HStack(spacing: 8) {
        StickerButton(control: TextFormatting(), limit: 1000, comment: true)
        Button {} label: { Image(systemName: "mic") }.buttonStyle(CommentActionStyle())
        Button {} label: { Image(systemName: "arrow.up") }.buttonStyle(CommentActionStyle(prominent: true))
      }
      .dynamicTypeSize(size)
      .environment(\.colorScheme, size.isAccessibilitySize ? .dark : .light)
      let host = UIHostingController(rootView: row)
      let bounds = host.sizeThatFits(in: CGSize(width: 320, height: 120))
      XCTAssertEqual(bounds.width, 3 * 44 + 2 * 8, accuracy: 0.5)
      XCTAssertEqual(bounds.height, 44, accuracy: 0.5)
    }
  }

  func testProfileValidation() throws {
    XCTAssertEqual(ProfileFields.normalizedName("  Sandy  猫   "), "Sandy 猫")
    XCTAssertNil(ProfileFields.nicknameError(String(repeating: "猫", count: 40)))
    XCTAssertNil(ProfileFields.nicknameError(String(repeating: "🐈", count: 20)))
    XCTAssertNotNil(ProfileFields.nicknameError(String(repeating: "🐈", count: 21)))
    for name in ["", "  ", "A.B", "昵称/B", "A\nB", "A#B", "\u{202E}name", String(repeating: "a", count: 41)] {
      XCTAssertNotNil(ProfileFields.nicknameError(name))
    }
    XCTAssertEqual(ProfileFields.publicURL(" https://example.org/profile?a=1#bio ")?.host, "example.org")
    for url in ["https://", "ftp://example.org", "http://example.org", "https://u:p@example.org",
                "https://example.org:0", "https://example.org:65536", "https://example.org/a b",
                "https://example.org:", "https://example.org/" + String(repeating: "a", count: 181)] {
      XCTAssertNil(ProfileFields.publicURL(url), url)
    }
    var fields = ProfileFields()
    fields.name = "  River   Moon  "
    fields.bio = "  夏日  "
    fields.city = " Lisbon "
    XCTAssertEqual(fields.values, ["name":"River Moon", "bio":"夏日", "city":"Lisbon", "website":""])
    fields.bio = String(repeating: "a", count: 301)
    fields.city = String(repeating: "b", count: 61)
    fields.website = "file:///tmp"
    XCTAssertNotNil(fields.bioError)
    XCTAssertNotNil(fields.cityError)
    XCTAssertNotNil(fields.websiteError)
  }

  func testLimitsAndDefinitiveRejection() throws {
    for (kind, period, limit) in [("standard","day",3),("long","week",1)] {
      let item: [String:Any] = ["kind":kind,"period":period,"limit":limit,"remaining":0,"allowed":false,"resetAt":1_800_000_000]
      let result = try JSONDecoder().decode(PublishingQuote.self, from: JSONSerialization.data(withJSONObject:item))
      XCTAssertFalse(result.allowed)
      XCTAssertTrue(result.allowance.contains("0/" + String(limit)))
      XCTAssertTrue(result.exhausted.contains(result.resetDescription))
    }
    var limited = ServiceError(message:"", error:"quota_exhausted")
    limited.httpStatus = 429
    XCTAssertTrue(limited.definitivelyRejected)
    var transient = ServiceError(message:"", error:"retry")
    transient.httpStatus = 429
    XCTAssertFalse(transient.definitivelyRejected)
  }

  func testUpgradePreservesPendingSubmission() throws {
    let prior = EditorDraft()
    let plist = try PropertyListEncoder().encode(prior)
    var legacy = try XCTUnwrap(PropertyListSerialization.propertyList(from: plist, format: nil) as? [String:Any])
    legacy["attemptedCost"] = 0
    let data = try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0)
    let decoded = try EditorDraft.decode(data)
    XCTAssertTrue(decoded.submitted)
    XCTAssertEqual(decoded.requestID, prior.requestID)
    XCTAssertFalse(try EditorDraft.decode(plist).submitted)
  }

  @MainActor func testClearCachePreservesEditorAndSession() async throws {
    let store = Store()
    let namespace = UUID().uuidString
    store.api.token = namespace
    store.editor.bind(namespace: namespace, user: "qa")
    defer { store.editor.unbind(erase: true) }
    let id = store.editor.create(kind: "long")
    store.editor.update(id) { $0.text = "Keep this draft" }
    XCTAssertTrue(store.editor.markAttempt(id, pending: true))
    let key = try XCTUnwrap(store.editor.current(id)?.requestID)
    // Isolate both cache tiers from unrelated requests in the host application.
    let shared = URLCache.shared
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(namespace, isDirectory:true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { URLCache.shared = shared; try? FileManager.default.removeItem(at: folder) }
    let cache = URLCache(memoryCapacity: 120_000, diskCapacity: 80_000_000, directory: folder)
    URLCache.shared = cache
    let url = try XCTUnwrap(URL(string: "https://example.invalid/" + namespace))
    let disk = URLRequest(url: url)
    let memory = URLRequest(url: url.appendingPathComponent("memory"))
    // A new URLCache may allocate its index asynchronously. Use a payload larger
    // than that index and the memory budget so we can observe the disk commit.
    let diskPayloadSize = 1_048_576
    for request in [disk, memory] {
      let response = try XCTUnwrap(HTTPURLResponse(url:try XCTUnwrap(request.url), statusCode:200,
        httpVersion:"HTTP/1.1", headerFields:["Cache-Control":"max-age=300"]))
      cache.storeCachedResponse(CachedURLResponse(response:response, data:Data(repeating:0x61,count:request == disk ? diskPayloadSize : 2_048),
        userInfo:nil, storagePolicy:request == disk ? .allowed : .allowedInMemoryOnly), for: request)
    }
    // The empty database has non-zero usage. Wait for the payload itself to reach disk.
    for _ in 0..<80 where cache.currentDiskUsage < diskPayloadSize {
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertGreaterThanOrEqual(cache.currentDiskUsage, diskPayloadSize)
    XCTAssertGreaterThan(cache.currentMemoryUsage, 0)
    XCTAssertNotNil(cache.cachedResponse(for: disk))
    XCTAssertNotNil(cache.cachedResponse(for: memory))
    let bytesBeforeClearing = store.cacheBytes
    let diskBytes = cache.currentDiskUsage
    XCTAssertGreaterThan(bytesBeforeClearing, 0)
    store.clearCache()
    // Do not fetch a disk entry between memory eviction and disk eviction.
    // Doing so puts the just-evicted image back in memory on a busy simulator.
    for _ in 0..<80 where cache.currentDiskUsage >= diskBytes || cache.currentMemoryUsage > 0 {
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertNil(cache.cachedResponse(for: disk))
    XCTAssertNil(cache.cachedResponse(for: memory))
    XCTAssertEqual(cache.currentMemoryUsage, 0)
    // The empty URLCache database retains its index files after its entries are gone.
    XCTAssertLessThan(store.cacheBytes, bytesBeforeClearing)
    XCTAssertEqual(store.api.token, namespace)
    store.editor.unbind(erase: false)
    store.editor.bind(namespace: namespace, user: "qa")
    let recovered = try XCTUnwrap(store.editor.current(id))
    XCTAssertEqual(recovered.requestID, key)
    XCTAssertTrue(recovered.submitted)
    XCTAssertEqual(recovered.text, "Keep this draft")
    XCTAssertEqual(recovered.kind, "long")
  }
}
