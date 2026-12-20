import XCTest
@testable import CatsAndDogs

final class TranslationPartsTests: XCTestCase {
  func testOnlyProseReachesTheTranslator() async throws {
    let original = """
      ## Good morning  [猫猫开心]\r
      > **Meet** @小猫 and ＠Duo_8 #街头 摄影# ＃Cafe\u{301}＃
      - Write to a.b+cat@dogs.example or https://example.org/a?q=犬#home
      1. Visit www.example.org and [狗狗大笑] example.org/dogs
      """
    let parts = TranslationParts(original)
    let translated = try await parts.translated { batch in
      XCTAssertEqual(batch.map(\.text), ["Good morning", "Meet", "and", "Write to", "or", "Visit", "and"])
      return batch.reversed().map { ($0.id, " " + $0.text.uppercased() + " ") }
    }
    let expected = """
      ## GOOD MORNING  [猫猫开心]\r
      > **MEET** @小猫 AND ＠Duo_8 #街头 摄影# ＃Cafe\u{301}＃
      - WRITE TO a.b+cat@dogs.example OR https://example.org/a?q=犬#home
      1. VISIT www.example.org AND [狗狗大笑] example.org/dogs
      """
    XCTAssertEqual(Array(translated.utf8), Array(expected.utf8))
    XCTAssertEqual(TranslationParts(translated).protected, parts.protected)
    XCTAssertNotEqual(TranslationParts(translated.replacingOccurrences(of: "@小猫", with: "@cat")).protected,
                      parts.protected)
  }

  func testAdjacentAndPairedTopics() {
    let text = "#猫猫 and #狗狗\n#街头 摄影# #春天#街上见\n＃Café＃ @Duo"
    XCTAssertEqual(TranslationParts(text).prose, "and 街上见")
    XCTAssertEqual(TranslationParts("[猫猫比心]\n123 #paws @guest https://cats.example").prose, "")
  }

  func testLongPostBatchesAndReassemblesWithoutSplittingGraphemes() async throws {
    let text = String(repeating: "日e\u{301}🌎", count: 4000)
      + String(repeating: "\n> A line of text.  ", count: 200)
    var calls = 0
    let result = try await TranslationParts(text).translated { batch in
      calls += 1
      XCTAssertLessThanOrEqual(batch.count, 16)
      for piece in batch {
        XCTAssertLessThanOrEqual(piece.text.count, 512)
        XCTAssertFalse(piece.text.hasSuffix("e"))
      }
      return batch
    }
    XCTAssertGreaterThan(calls, 1)
    XCTAssertEqual(Array(result.utf8), Array(text.utf8))
  }

  func testNeverAcceptsMissingDuplicateUnknownOrBlankResults() async {
    let parts = TranslationParts("Hello\nWorld")
    for bad in [[], [("0", "好")], [("0", "好"), ("0", "坏")],
                [("0", "好"), ("1", "换行符")], [("0", "好"), ("2", "  \n")]] {
      do {
        _ = try await parts.translated { _ in bad }
        XCTFail("Incomplete translation accepted")
      } catch {
        XCTAssertTrue(error is Issue)
      }
    }
  }

  func testCancellationDuringTranslationDiscardsTheEntireResult() async {
    let parts = TranslationParts(String(repeating: "Hello\n", count: 30))
    let result = await Task {
      try await parts.translated { batch in
        withUnsafeCurrentTask { $0?.cancel() }
        return batch
      }
    }.result
    guard case .failure(let error) = result else { return XCTFail("Cancelled translation was applied") }
    XCTAssertTrue(error is CancellationError)
  }
}
