import XCTest
@testable import CatsAndDogs

final class SearchTopicsTests: XCTestCase {
  private func make(_ names: [String], suggested: [String]? = nil) throws -> SearchTopics {
    var result: [String:Any] = ["items": names.enumerated().map {
      ["topic":$0.element, "postCount":1, "score":100 - $0.offset] as [String:Any]
    }]
    if let suggested {
      result["searchSuggestions"] = suggested.map { ["topic":$0, "postCount":1, "score":999] as [String:Any] }
    }
    let data = try JSONSerialization.data(withJSONObject: result)
    return SearchTopics(try JSONDecoder().decode(TrendSnapshot.self, from: data))
  }

  func testPrivateOrderingNeverChangesPublicHeatOrExposesHiddenTopics() throws {
    let topics = try make(["散步", "猫咪打盹", "落日"], suggested:["已屏蔽", "落日", "落日", "猫咪打盹"])
    XCTAssertEqual(topics.placeholder(), "#落日# · 热度 98")
    XCTAssertEqual(topics.personal.map(\.topic), ["落日", "猫咪打盹", "散步"])
    XCTAssertEqual(topics.hot.map(\.topic), ["散步", "猫咪打盹", "落日"])
    XCTAssertTrue(topics.matches("已屏蔽").isEmpty)
  }

  func testFallbackAndUnicode() throws {
    XCTAssertEqual(SearchTopics(nil).placeholder(), "搜索帖子")
    XCTAssertTrue(try make([]).personal.isEmpty)
    let topics = try make(["街头摄影", "猫咪的日常", "午后散步", "Spring Walk"])
    XCTAssertEqual(topics.placeholder(), "#街头摄影# · 热度 100")
    XCTAssertEqual(topics.matches("＃街影＃").first?.topic, "街头摄影")
    XCTAssertEqual(topics.matches("猫常").count, 0)
    XCTAssertEqual(topics.matches("猫日").first?.topic, "猫咪的日常")
    XCTAssertEqual(topics.matches("ＷＡＬＫ  spr").first?.topic, "Spring Walk")
    XCTAssertTrue(topics.matches("＃  ＃").isEmpty)
    XCTAssertEqual(topics.matches("散步 午后").count, 1)
  }

  func testTruncationKeepsHeatAndOriginalTopic() throws {
    let topic = "春天在阳台种了一盆猫草"
    let topics = try make([topic])
    XCTAssertEqual(topics.placeholder { $0.count <= 16 }, "#春天在阳…# · 热度 100")
    XCTAssertEqual(topics.personal.first?.topic, topic)
  }

  func testMatchingOrderAndUpperBound() throws {
    let topics = try make(["CAT", "ＣＡＴ", "猫咪日常", "猫的午后", "猫咪常", "猫咪要常"])
    XCTAssertEqual(topics.hot.count, 5)
    XCTAssertEqual(topics.matches("猫咪常").map(\.topic), ["猫咪常", "猫咪日常", "猫咪要常"])
    XCTAssertTrue(topics.matches(String(repeating: "CAT ", count: 31)).isEmpty)
  }

  func testTyposAndDirectResults() throws {
    let topics = try make(["Parkour", "Parks", "Park", "Pork", "派对"])
    XCTAssertEqual(topics.matches("park").map(\.topic), ["Park","Parkour","Parks"])
    XCTAssertEqual(topics.matches("pork").first?.topic, "Pork")
    XCTAssertEqual(topics.matches("parkouur").first?.topic, "Parkour")
    XCTAssertEqual(topics.matches("pakour").first?.topic, "Parkour")
    XCTAssertTrue(topics.matches("xax").isEmpty)
    XCTAssertTrue(topics.matches("pzrx").isEmpty)
  }
}
