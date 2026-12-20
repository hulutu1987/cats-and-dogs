import XCTest
import UIKit
@testable import CatsAndDogs

final class MediaEditorTests: XCTestCase {
  func testInlineCursorAndCoverSwitch() {
    var d = EditorDraft()
    d.kind = "long"
    d.text = "  \n一\n二\n三\n  "
    XCTAssertEqual(d.insertionPoint(at: 3), 0)
    XCTAssertEqual(d.insertionPoint(at: 4), 1)
    XCTAssertEqual(d.insertionPoint(at: 5), 1)
    XCTAssertEqual(d.insertionPoint(at: 6), 2)
    XCTAssertNil(d.insertionPoint(at: 8))
    d.attachments = ["a","b"].map { EditorAttachment(id: $0, kind: "image", byteCount: 5, remote: nil) }
    d.useAsCover("a"); d.useAsCover("b")
    XCTAssertEqual(d.orderedMedia.map(\.id), ["b","a"])
    XCTAssertEqual(d.inlineMedia.map(\.id), ["a"])
    d.articleTitle = "一\n二"
    d.articleLead = "前文"
    XCTAssertNotNil(d.articleIssue)
  }

  func testNineItemsAndLegacyLayoutSwitchKeepEveryAttachment() throws {
    var draft = EditorDraft()
    draft.attachments = (0..<9).map { EditorAttachment(id: String($0), kind: "image", byteCount: 3, remote: nil) }
    for layout in ["grid4", "grid6", "grid9", "horizontal"] {
      draft.layout = layout
      XCTAssertEqual(draft.orderedMedia.count, 9)
      XCTAssertEqual(draft.wireLayout, layout)
    }
    draft.moveMedia("0", to: "8")
    XCTAssertEqual(draft.orderedMedia.map(\.id), ["1","2","3","4","5","6","7","8","0"])
    draft.changeKind("long")
    XCTAssertEqual(draft.cover?.id, "1")
    XCTAssertEqual(draft.wireLayout, "stack")
    draft.moveMedia("1", to: "2")
    XCTAssertEqual(draft.cover?.id, "1")
    draft.changeKind("standard")
    XCTAssertEqual(draft.wireLayout, "horizontal")
    XCTAssertEqual(draft.orderedMedia.count, 9)
    let data = try PropertyListEncoder().encode(draft)
    XCTAssertEqual(try EditorDraft.decode(data).orderedMedia.map(\.id), draft.orderedMedia.map(\.id))
  }

  @MainActor func testArticleCoverInlineSlotsPersistenceAndRejection() throws {
    let db = EditorDraftLibrary(), user = UUID().uuidString
    db.bind(namespace: "article-tests", user: user)
    defer { db.unbind(erase: true) }
    let id = db.create(kind: "long")
    db.update(id) { $0.articleTitle = "海岸" }
    db.close(id)
    XCTAssertNotNil(db.current(id))
    db.update(id) { $0.articleLead = "前文"; $0.text = "甲\n乙\n丙" }
    let bytes = Data([3, 7])
    try db.attach(bytes, kind: "video", to: id)
    XCTAssertThrowsError(try db.attach(bytes, kind: "video", to: id, asCover: true))
    XCTAssertNotNil(db.current(id)?.articleIssue)
    try db.attach(bytes, kind: "image", to: id, asCover: true)
    try db.attach(bytes, kind: "image", to: id, afterParagraph: 1)
    let stored = try XCTUnwrap(db.current(id))
    let cover = try XCTUnwrap(stored.cover)
    XCTAssertNil(stored.articleIssue)
    XCTAssertEqual(stored.mediaParagraphs, [1, 3])
    XCTAssertEqual(stored.orderedMedia.map(\.kind), ["image","image","video"])
    let video = stored.inlineMedia[1]
    XCTAssertThrowsError(try db.applyPhoto(bytes, replacing: video, in: id))
    db.update(id) { $0.moveMedia(video.id, to: stored.inlineMedia[0].id) }
    XCTAssertEqual(db.current(id)?.mediaParagraphs, [1,3])
    XCTAssertEqual(db.current(id)?.inlineMedia.first?.id, video.id)
    db.update(id) { $0.place(video.id, after: 0); $0.text = "甲\n乙" }
    db.unbind(erase: false); db.bind(namespace: "article-tests", user: user)
    let saved = try XCTUnwrap(db.current(id))
    XCTAssertEqual(saved.mediaParagraphs, [0,2])
    XCTAssertEqual(saved.articleTitle, "海岸")
    XCTAssertEqual(saved.articleLead, "前文")
    XCTAssertEqual(saved.cover?.id, cover.id)
    XCTAssertEqual(saved.wirePlacement, "after")
    db.rejectGeneratedMedia(id, index: 2)
    XCTAssertTrue(db.current(id)?.orderedMedia[2].isGenerated == true)
    XCTAssertThrowsError(try db.applyPhoto(bytes, replacing: saved.orderedMedia[2], in: id))
    db.remove(cover, from: id)
    XCTAssertNil(db.current(id)?.cover)
    XCTAssertNotNil(db.current(id)?.articleIssue)
  }

  @MainActor func testPhotoEditsRoundTripAndRespectPendingSubmissions() throws {
    let db = EditorDraftLibrary(), user = UUID().uuidString
    db.bind(namespace: "media-tests", user: user)
    defer { db.unbind(erase: true) }
    let id = db.create()
    let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
    let data = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 80), format: fmt).pngData { context in
      UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 60, height: 80))
      UIColor.green.setFill(); context.fill(CGRect(x: 60, y: 0, width: 60, height: 80))
    }
    try db.attach(data, kind: "image", to: id)
    let item = try XCTUnwrap(db.current(id)?.attachments.first)
    let original = try PhotoAdjustment.open(data)
    var adjustment = PhotoAdjustment()
    adjustment.rotate(); adjustment.mirror(); adjustment.brightness = 0.05
    let rotated = try adjustment.render(original)
    XCTAssertEqual(rotated.width, 80); XCTAssertEqual(rotated.height, 120)
    adjustment.fit(1, image: CGSize(width: 80, height: 120))
    let output = try adjustment.export(original)
    let edited = try PhotoAdjustment.open(output)
    XCTAssertEqual(edited.width, 80)
    XCTAssertEqual(edited.height, 80)
    try db.applyPhoto(output, replacing: item, in: id)
    db.unbind(erase: false); db.bind(namespace: "media-tests", user: user)
    let changed = try XCTUnwrap(db.current(id)?.attachments.first)
    XCTAssertNotEqual(changed.id, item.id)
    XCTAssertEqual(try db.data(changed, draft: id), output)
    XCTAssertThrowsError(try db.applyPhoto(data, replacing: item, in: id))
    for _ in 0..<8 { try db.attach(data, kind: "image", to: id) }
    XCTAssertThrowsError(try db.attach(data, kind: "image", to: id))
    XCTAssertTrue(db.markAttempt(id, pending: true))
    db.remove(changed, from: id)
    XCTAssertThrowsError(try db.applyPhoto(data, replacing: changed, in: id))
    XCTAssertEqual(try db.data(changed, draft: id), output)
  }
}
