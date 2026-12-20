import LinkPresentation
import SwiftUI
import UIKit
import XCTest
@testable import CatsAndDogs

final class PostDownloadTests: XCTestCase {
  private func post(_ fields: [String: Any] = [:]) throws -> Post {
    let defaults: [String: Any] = [
      "id": "1", "authorId": "cat", "authorName": "橘子汽水", "createdAt": 1767225599,
      "visibility": "public", "moderationStatus": "published", "text": "潮水退了，沙滩上有一串小脚印。",
      "likes": 0, "dislikes": 0, "myReaction": 0, "commentCount": 0
    ]
    let data = try JSONSerialization.data(withJSONObject: defaults.merging(fields) { _, new in new })
    return try JSONDecoder().decode(Post.self, from: data)
  }

  private var repost: [String: Any] {
    ["originalId": "2", "originalAuthorId": "dog", "originalAuthorName": "一颗椰子",
     "originalCreatedAt": 1767225539, "imagePath": "/v1/media/2", "commentary": "周末一起去海边吧！"]
  }

  func testOnlySourceAuthorCanExportUnmarkedPhotoOrMovie() throws {
    let own = try XCTUnwrap(MediaCredit(post()))
    XCTAssertEqual(own.choices(for: "image", viewer: "cat"), [.originalPhoto, .creditedPhoto])
    XCTAssertEqual(own.choices(for: "video", viewer: "cat"), [.video])
    let source = try XCTUnwrap(MediaCredit(post(repost)))
    XCTAssertEqual(source.name, "一颗椰子")
    XCTAssertEqual(MediaCredit.date(source.created, zone: .gmt), "2025-12-31 23:58")
    XCTAssertEqual(source.choices(for: "image", viewer: "cat"), [.creditedPhoto])
    XCTAssertEqual(source.choices(for: "video", viewer: "cat"), [])
    XCTAssertEqual(source.choices(for: "video", viewer: "dog"), [.video])
    XCTAssertEqual(source.choices(for: "image", viewer: nil), [])
    XCTAssertNil(try MediaCredit(post(["originalId": "2"])))
    let raw = Data([0, 1, 2])
    XCTAssertThrowsError(try PostDownload.originalPhoto.export(raw, credit: source, kind: "image", viewer: "cat"))
    XCTAssertThrowsError(try PostDownload.creditedPhoto.export(raw, credit: source, kind: "image", viewer: "cat"))
    XCTAssertThrowsError(try PostDownload.video.export(raw, credit: source, kind: "video", viewer: "cat"))
    XCTAssertThrowsError(try PostDownload.video.export(raw, credit: source, kind: "image", viewer: "dog"))
    XCTAssertEqual(try PostDownload.video.export(raw, credit: source, kind: "video", viewer: "dog"), raw)
    XCTAssertEqual(try PostDownload.originalPhoto.export(raw, credit: source, kind: "image", viewer: "dog"), raw)
  }

  func testCreditedPhotoHasVisibleTopRightWatermark() throws {
    let source = try XCTUnwrap(MediaCredit(post()))
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let canvas = CGRect(x: 0, y: 0, width: 800, height: 600)
    let white = UIGraphicsImageRenderer(size: canvas.size, format: format).image { context in
      UIColor.white.setFill()
      context.fill(canvas)
    }
    let exported = try PostDownload.creditedPhoto.export(XCTUnwrap(white.pngData()), credit: source,
                                                        kind: "image", viewer: "dog")
    let image = try XCTUnwrap(UIImage(data: exported)?.cgImage)
    XCTAssertEqual(image.width, 800)
    XCTAssertEqual(image.height, 600)
    var bytes = [UInt8](repeating: 0, count: 800 * 600)
    try bytes.withUnsafeMutableBytes { buffer in
      let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 800, height: 600,
                                            bitsPerComponent: 8, bytesPerRow: 800,
                                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
      context.draw(image, in: canvas)
    }
    func at(_ x: Int, _ y: Int) -> UInt8 { bytes[800 * y + x] }
    XCTAssertLessThan(at(778, 27), 160)
    XCTAssertGreaterThan(at(22, 27), 250)
    XCTAssertGreaterThan(at(778, 575), 250)
    XCTAssertTrue((18...38).contains { y in (648...772).contains { x in at(x, y) > 220 } })
    XCTAssertTrue((43...58).contains { y in (648...772).contains { x in at(x, y) > 220 } })
  }

  @MainActor func testCardSizesAndShareEligibility() throws {
    let coast = try XCTUnwrap(UIImage(named: "art_coast"))
    let quoted = try ShareArtwork(post: post(repost), cover: coast)
    let plain = try ShareArtwork(post: post(), cover: nil)
    XCTAssertTrue(quoted.caption.contains("周末一起去海边吧！"))
    XCTAssertEqual(quoted.card.cgImage?.width, 1200)
    XCTAssertEqual(quoted.card.cgImage?.height, 1400)
    XCTAssertEqual(plain.card.cgImage?.width, 1200)
    XCTAssertEqual(plain.card.cgImage?.height, 900)
    for (label, image) in [("repost", quoted.card), ("text", plain.card)] {
      let attachment = XCTAttachment(image: image)
      attachment.name = "share-" + label
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    XCTAssertTrue(try plain.stillMatches(post(["likes": 3])))
    XCTAssertFalse(try plain.stillMatches(post(["text": "已经编辑过"])))
    for fields in [["visibility": "private"], ["moderationStatus": "pending"], ["aiLabel": "ai_generated"],
                   ["originalId": "2"]] {
      let unavailable = try post(fields)
      XCTAssertThrowsError(try ShareArtwork(post: unavailable, cover: coast))
      XCTAssertFalse(plain.stillMatches(unavailable))
    }
  }

  func testSocialComposersEncodeExactlyOneLink() throws {
    let link = try XCTUnwrap(URL(string: "https://catsdogs-example.web.app/p/0123456789abcdef0123456789abcdef"))
    let caption = "🐾 C++ & cats&dogs #周末# ?url=另一个链接"
    for (target, host, path, key) in [(PostShareTarget.x, "twitter.com", "/intent/tweet", "text"),
                                       (.weibo, "service.weibo.com", "/share/share.php", "title")] {
      let url = try XCTUnwrap(target.composer(link: link, caption: caption))
      XCTAssertEqual(url.scheme, "https")
      XCTAssertEqual(url.host, host)
      XCTAssertEqual(url.path, path)
      XCTAssertNil(url.fragment)
      XCTAssertFalse(url.absoluteString.contains("+"))
      XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                     [URLQueryItem(name: "url", value: link.absoluteString), URLQueryItem(name: key, value: caption)])
    }
    for target in [PostShareTarget.messages, .wechat, .more, .copy, .imageOnly] {
      XCTAssertNil(target.composer(link: link, caption: caption))
      XCTAssertEqual(target.needsLink, target != .imageOnly)
    }
  }

  @MainActor func testWeChatSuppliesOneTextItemWithVerifiedLinkAndSeparateCopyAction() throws {
    let page = try XCTUnwrap(URL(string: "https://catsdogs-example.web.app/p/0123456789abcdef0123456789abcdef"))
    XCTAssertNil(PostShareTarget.wechat.nativeDestination(link: page, caption: "测试"))
    let source = PostShareSource.wechat(page, "🐾 #猫和狗# C++ & 100%")
    XCTAssertEqual(source.items.count, 1)
    XCTAssertEqual(source.items.first as? String, "🐾 #猫和狗# C++ & 100%\n" + page.absoluteString)
    XCTAssertEqual(PostShareSource.wechat(page, "").items.first as? String, page.absoluteString)
    let action = try XCTUnwrap(source.extraActions?.first)
    XCTAssertEqual(action.activityTitle, "复制链接并打开微信")
    XCTAssertTrue(action.canPerform(withActivityItems: source.items))
    XCTAssertFalse(action.canPerform(withActivityItems: ["别的帖子"]))
    XCTAssertFalse(action.canPerform(withActivityItems: [page, UIImage()]))
    XCTAssertNil(PostShareSource.image(UIImage()).extraActions)
    XCTAssertNil(PostShareSource.link(page, try ShareArtwork(post: post(), cover: nil)).extraActions)
  }

  func testNativeWeiboRoute() throws {
    let page = try XCTUnwrap(URL(string: "https://catsdogs-example.web.app/p/0123456789abcdef0123456789abcdef"))
    let text = "🐾 #猫和狗# C++ & 100% ?foo=bar"
    let wb = try XCTUnwrap(PostShareTarget.weibo.nativeDestination(link: page, caption: text))
    XCTAssertEqual(wb.scheme, "sinaweibo")
    XCTAssertEqual(wb.host, "share")
    XCTAssertNil(wb.fragment)
    XCTAssertFalse(wb.absoluteString.contains("+"))
    XCTAssertEqual(URLComponents(url: wb, resolvingAgainstBaseURL: false)?.queryItems,
                   [URLQueryItem(name: "content", value: text + "\n" + page.absoluteString)])
    for target in [PostShareTarget.x, .copy, .imageOnly, .more, .messages] {
      XCTAssertNil(target.nativeDestination(link: page, caption: text))
    }
  }

  @MainActor func testSystemShareUsesURLWithCardMetadataAndNoCompetingAttachment() throws {
    let link = try XCTUnwrap(URL(string: "https://catsdogs-example.web.app/p/0123456789abcdef0123456789abcdef"))
    let artwork = try ShareArtwork(post: post(), cover: nil)
    let items = PostShareSource.link(link, artwork).items
    XCTAssertEqual(items.count, 1)
    let source = try XCTUnwrap(items.first as? UIActivityItemSource)
    let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
    XCTAssertEqual(source.activityViewControllerPlaceholderItem(sheet) as? URL, link)
    XCTAssertEqual(source.activityViewController(sheet, itemForActivityType: .message) as? URL, link)
    XCTAssertEqual(source.activityViewController(sheet, itemForActivityType: nil) as? URL, link)
    let metadata = source.activityViewControllerLinkMetadata?(sheet)
    XCTAssertEqual(metadata?.url, link)
    XCTAssertEqual(metadata?.title, artwork.caption)
    XCTAssertNotNil(metadata?.imageProvider)
    let imageOnly = PostShareSource.image(artwork.card).items
    XCTAssertEqual(imageOnly.count, 1)
    XCTAssertTrue(imageOnly.first is UIImage)
  }

  @MainActor func testNarrowShareShortcuts() {
    for size in [DynamicTypeSize.large, .accessibility5] {
      let grid = PostShareShortcuts { _ in }.dynamicTypeSize(size)
      let view = UIHostingController(rootView: grid)
      let measured = view.sizeThatFits(in: CGSize(width: 280, height: 330))
      XCTAssertLessThanOrEqual(measured.width, 280)
      XCTAssertGreaterThanOrEqual(measured.height, 44)
    }
  }
}
