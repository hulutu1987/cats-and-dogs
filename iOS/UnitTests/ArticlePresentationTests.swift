import SwiftUI
import XCTest
@testable import CatsAndDogs

final class ArticlePresentationTests: XCTestCase {
  func testPostBoardsKeepServerOrderAndClock() throws {
    let input = #"""
      {"items":[{"topic":"早晨","postCount":1,"score":3}],
       "shortPosts":[{"postId":"7","authorName":"洛洛","title":"相遇","score":8,"catLikes":1,"dogLikes":0},
                     {"postId":"2","authorName":"米拉","title":"下雨了","score":8}],
       "longPosts":[{"postId":"9","authorName":"安安","title":"山林手记","score":10,"coverPath":"/v1/media/9"},
                    {"postId":"6","authorName":"乐乐","title":"过去的信","score":7}],
       "serverTime":1215,"nextRefreshAt":1800}
      """#
    let boards = try JSONDecoder().decode(TrendSnapshot.self, from: Data(input.utf8))
    XCTAssertEqual(boards.posts(for: .shortPosts).map(\.postId), ["7", "2"])
    XCTAssertEqual(boards.posts(for: .shortPosts).first?.authorName, "洛洛")
    XCTAssertEqual(boards.posts(for: .longPosts).first?.coverPath, "/v1/media/9")
    XCTAssertEqual(boards.posts(for: .longPosts).last?.title, "过去的信")
    XCTAssertNil(boards.posts(for: .longPosts).last?.coverPath)
    XCTAssertTrue(boards.entries(for: .longPosts).isEmpty)
    XCTAssertTrue(boards.posts(for: .all).isEmpty)
    XCTAssertEqual(boards.refreshDelay, 585)
    let old = try JSONDecoder().decode(TrendSnapshot.self, from: Data(#"{"items":[]}"#.utf8))
    XCTAssertTrue(old.posts(for: .shortPosts).isEmpty)
    XCTAssertTrue(old.posts(for: .longPosts).isEmpty)
  }

  func testInlineOrderPreservesTiesAndBoundsAfterEdits() {
    XCTAssertEqual(
      ArticleBlock.ordered(text: "甲\n乙\n丙", mediaCount: 5, positions: [2, 0, 2, 20]),
      [.attachment(1), .prose("甲\n乙"), .attachment(0), .attachment(2),
       .prose("丙"), .attachment(3), .attachment(4)])
    XCTAssertEqual(
      ArticleBlock.ordered(text: "甲\n\n乙", mediaCount: 2, positions: [-1, 2]),
      [.attachment(0), .prose("甲\n"), .attachment(1), .prose("乙")])
    XCTAssertEqual(
      ArticleBlock.ordered(text: "旧文", mediaCount: 1, positions: nil),
      [.prose("旧文"), .attachment(0)])
    XCTAssertEqual(ArticleBlock.ordered(text: "", mediaCount: 0, positions: nil), [])
  }

  @MainActor func testArticleHeaderAndBodyRemainSeparateAfterTranslation() throws {
    let input = #"""
      {"id":"1","authorId":"2","authorName":"阿毛","visibility":"public","createdAt":12,
       "likes":0,"dislikes":0,"myReaction":0,"commentCount":0,"kind":"long","layout":"stack",
       "articleTitle":"雨","articleLead":"雨天\n散步","text":"甲\n乙","mediaParagraphs":[1],
       "attachments":[{"id":"3","kind":"image","path":"cover"},{"id":"4","kind":"video","path":"movie"}]}
      """#
    let post = try JSONDecoder().decode(Post.self, from: Data(input.utf8))
    XCTAssertEqual(post.readingSource(), "雨\n雨天\n散步")
    XCTAssertEqual(post.readingSource(expanded: true), "雨\n雨天\n散步\n甲\n乙")
    let card = PostBodyView.reading(post, display: "Rain\nRainy\nWalk")
    XCTAssertEqual(card.articleTitle, "Rain")
    XCTAssertEqual(card.articleLead, "Rainy\nWalk")
    XCTAssertEqual(card.text, "")
    let detail = PostBodyView.reading(post, display: "Rain\nRainy\nWalk\nA\nB", expanded: true)
    XCTAssertEqual(detail.text, "A\nB")
    XCTAssertEqual(detail.media.map(\.id), ["3", "4"])
    XCTAssertEqual(detail.mediaParagraphs, [1])
    let bad = PostBodyView.reading(post, display: "Rain\nA", expanded: true)
    XCTAssertEqual(bad.articleTitle, post.articleTitle)
    XCTAssertEqual(bad.text, post.text)
  }

  @MainActor func testGridCellsAndOverflowGroups() {
    struct Sample: Identifiable { let id: Int }
    func height(_ layout: String, count: Int) -> CGFloat {
      let grid = PostMediaGrid(items: (0..<count).map(Sample.init), layout: layout) { _ in Color.blue }
      let view = UIHostingController(rootView: grid)
      return view.sizeThatFits(in: CGSize(width: 303, height: 2000)).height
    }
    XCTAssertEqual(height("grid4", count: 4), 303, accuracy: 1)
    XCTAssertEqual(height("grid6", count: 6), 201, accuracy: 1)
    XCTAssertEqual(height("grid9", count: 9), 303, accuracy: 1)
    XCTAssertEqual(height("grid4", count: 5), 303 + 8 + 150, accuracy: 1)
    XCTAssertEqual(height("grid6", count: 9), 201 + 8 + 99, accuracy: 1)
    XCTAssertEqual(height("horizontal", count: 9), 112, accuracy: 1)
  }
}
