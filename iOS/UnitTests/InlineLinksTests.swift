import XCTest
@testable import CatsAndDogs

final class InlineLinksTests: XCTestCase {
  func testProseAndQuery() throws {
    let raw = "猫咪🐾（example.org/相册?cat=1&dog=2#图），看 (https://x.com/cats_(dog))."
    let links = InlineLink.find(in: raw)
    XCTAssertEqual(links.map(\.text), ["example.org/相册?cat=1&dog=2#图", "https://x.com/cats_(dog)"])
    let first = try XCTUnwrap(links.first)
    XCTAssertEqual(first.url.scheme, "https")
    XCTAssertEqual(first.url.host, "example.org")
    XCTAssertEqual(first.url.query, "cat=1&dog=2")
    XCTAssertEqual(InlineLink.find(in: "www.example.org!").first?.url.absoluteString, "https://www.example.org")
  }
  func testNoPartialAddresses() {
    for value in ["a@cats.com", "https://alice@example.org", "https://cats.com@example.org",
                  "javascript:example.org", "file://example.org", "http://127.0.0.1:8000",
                  "https://abc.local", "https://abc.internal", "http://cats.org:99999"] {
      XCTAssertTrue(InlineLink.find(in: value).isEmpty, value)
      XCTAssertNil(InlineLink.destination(value), value)
    }
  }
  func testOnlySelectedOccurrenceIsCorrected() throws {
    let input = "🐈‍⬛ cats.org 与 cats.org"
    let link = try XCTUnwrap(InlineLink.find(in: input).last)
    XCTAssertEqual(link.replaced(in: input, with: "dogs.org"), "🐈‍⬛ cats.org 与 dogs.org")
    XCTAssertNil(link.replaced(in: "X"+input, with: "dogs.org"))
  }
  func testSocialCaptionDoesNotSupplyUnverifiedExtraLinks() {
    let caption = ShareArtwork.activityCaption(title:"🐾 cats.org 和 https://example.org/path", author:"dogs.org")
    XCTAssertTrue(InlineLink.find(in: caption).isEmpty)
    XCTAssertTrue(caption.contains("[链接]"))
  }
  func testTruncationAndFormatting() {
    let input = AttributedString("🐕 x.com 与 cats.org")
    let styled = InlineLink.styled(input)
    XCTAssertEqual(String(styled.characters), String(input.characters))
    XCTAssertEqual(styled.runs.compactMap { $0.link?.host }, ["x.com","cats.org"])
    XCTAssertEqual(InlineLink.styled(input, truncated: true).runs.compactMap { $0.link?.host }, ["x.com"])
  }

  func testQuotedShareLinksAndTrustedReaderNavigation() throws {
    let token = String(repeating: "19af", count: 8)
    let root = "https://catsdogs-example.web.app"
    let page = try XCTUnwrap(URL(string: root + "/p/" + token))
    let destination = try XCTUnwrap(URL(string: "catsdogs://post/1800000000001200"))
    let links = InlineLink.find(in: "看看「\(page)」和『\(page)』。")
    XCTAssertEqual(links.map(\.url), [page, page])
    XCTAssertTrue(SharedPostReader.allowsOpen(page: page, destination: destination))
    let alias = try XCTUnwrap(URL(string: "https://catsdogs-example.firebaseapp.com/p/\(token)/?from=weibo"))
    XCTAssertTrue(SharedPostReader.allowsOpen(page: alias, destination: destination))
    for raw in ["https://example.com/p/\(token)", root + ".example.org/p/" + token, root + "/p/not-a-token",
                root + "/p/" + token + "/another", root + ":8443/p/" + token, "http://catsdogs-example.web.app/p/\(token)"] {
      XCTAssertFalse(SharedPostReader.allowsOpen(page: try XCTUnwrap(URL(string: raw)), destination: destination))
    }
    for raw in ["catsdogs://profile/12", "catsdogs://post/12/comment/19", "catsdogs://post/1?commentId=2",
                "catsdogs://post/0", "catsdogs://post/4#more", "https://example.com/2"] {
      XCTAssertFalse(SharedPostReader.allowsOpen(page: page, destination: try XCTUnwrap(URL(string: raw))))
    }
  }
}
