import UIKit
import XCTest
@testable import CatsAndDogs

final class AvatarTests: XCTestCase {
  @MainActor func testPresetsUseExactlyTwentyDistinctAvailableResources() throws {
    let names = AvatarImages.cats + AvatarImages.dogs
    XCTAssertEqual(names.count, 20)
    XCTAssertEqual(Set(names).count, 20)
    var decoded = Set<Data>()
    for name in names {
      XCTAssertTrue(AvatarImages.isPreset(name))
      let art = try XCTUnwrap(UIImage(named: "avatar_" + name))
      XCTAssertEqual(art.size.width, art.size.height)
      decoded.insert(try XCTUnwrap(art.pngData()))
    }
    XCTAssertEqual(decoded.count, 20)
    XCTAssertEqual(AvatarImages.label("dog_10"), "狗狗 10")
    for invalid in ["", "cat_1", "dog_00", "dog_11", "cat_01.jpg", "cat_01\n", "../../dog_03"] {
      XCTAssertFalse(AvatarImages.isPreset(invalid))
    }
  }

  func testEditPreservesAvatarUnlessSpecificallyChanged() throws {
    func fields(_ person: String) throws -> ProfileFields {
      ProfileFields(try JSONDecoder().decode(Person.self, from: Data(person.utf8)))
    }
    let old = try fields(#"{"id":"42","name":"Nova","bio":""}"#)
    XCTAssertEqual(old.avatar, "")
    let pet = try fields(#"{"id":"42","name":"Nova","bio":"","avatar":"cat_10"}"#)
    XCTAssertEqual(pet.updates(from: old), ["avatar":"cat_10"])
    XCTAssertEqual(old.updates(from: pet), ["avatar":""])
    var edited = pet
    edited.city = "  Paris "
    XCTAssertEqual(edited.updates(from: pet), ["city":"Paris"])
    XCTAssertEqual(edited.updates(from: old), ["city":"Paris","avatar":"cat_10"])
    XCTAssertTrue(pet.updates(from: pet).isEmpty)
  }

  func testCropIsSquareClampedAndRotationKeepsSelectedPixels() {
    var crop = AvatarCrop()
    let bounds = CGRect(x: 10, y: 25, width: 400, height: 200)
    XCTAssertEqual(crop.square(in: bounds), CGRect(x: 110, y: 25, width: 200, height: 200))
    crop.zoom = 16
    crop.center = CGPoint(x: 2, y: -1)
    crop.constrain(to: bounds.size)
    XCTAssertEqual(crop.zoom, 4)
    XCTAssertEqual(crop.square(in: bounds), CGRect(x: 360, y: 25, width: 50, height: 50))
    let before = crop
    crop.rotate()
    XCTAssertEqual(crop.square(in: CGRect(x: 0, y: 0, width: 200, height: 400)), CGRect(x: 150, y: 350, width: 50, height: 50))
    for _ in 0..<3 { crop.rotate() }
    XCTAssertEqual(crop, before)
    crop.zoom = 0
    crop.constrain(to: bounds.size)
    XCTAssertEqual(crop.zoom, 1)
  }

  @MainActor func testCropKeepsCorrectAreaExportsSmallCleanJPEGAndCanBeEditedAgain() throws {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let source = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 320), format: format).image { c in
      UIColor.red.setFill()
      c.fill(CGRect(x: 0, y: 0, width: 320, height: 320))
      UIColor.blue.setFill()
      c.fill(CGRect(x: 320, y: 0, width: 320, height: 320))
    }
    let bitmap = try AvatarImages.open(XCTUnwrap(source.pngData()))
    var crop = AvatarCrop()
    crop.center = CGPoint(x: 0.75, y: 0.5)
    crop.rotate()
    let value = try crop.export(crop.oriented(bitmap))
    let photo = try XCTUnwrap(AvatarImages.photo(value))
    let pixels = try XCTUnwrap(photo.cgImage)
    XCTAssertEqual(pixels.width, 256)
    XCTAssertEqual(pixels.height, 256)
    let data = try XCTUnwrap(Data(base64Encoded: String(value.dropFirst(5))))
    XCTAssertLessThanOrEqual(data.count, 49_152)
    for marker in ["Exif", "GPS", "ICC_PROFILE", "http://ns.adobe.com"] {
      XCTAssertNil(data.range(of: Data(marker.utf8)))
    }
    let pixel = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    pixel.draw(pixels, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let rgb = try XCTUnwrap(pixel.data).assumingMemoryBound(to: UInt8.self)
    XCTAssertGreaterThan(rgb[2], 240)
    XCTAssertLessThan(rgb[0], 15)
    XCTAssertNotNil(try AvatarImages.open(data))
    XCTAssertTrue(try AvatarCrop(zoom: 2).export(pixels).hasPrefix("jpeg:"))
    let coast = try XCTUnwrap(UIImage(named: "art_coast")?.cgImage)
    let sample = try XCTUnwrap(Data(base64Encoded: String(try AvatarCrop().export(coast).dropFirst(5))))
    let attachment = XCTAttachment(data: sample, uniformTypeIdentifier: "public.jpeg")
    attachment.name = "iOS-avatar-sample"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor func testInvalidRemoteImagesFallBackWithoutAcceptingOtherTypesOrWrongSize() throws {
    let art = try XCTUnwrap(UIImage(named: "art_coast"))
    XCTAssertNil(AvatarImages.photo("jpeg:" + (try XCTUnwrap(art.pngData())).base64EncodedString()))
    XCTAssertNil(AvatarImages.photo("jpeg:" + (try XCTUnwrap(art.jpegData(compressionQuality: 0.1))).base64EncodedString()))
    XCTAssertNil(AvatarImages.photo("jpeg:bad data"))
    XCTAssertNil(AvatarImages.photo("jpeg:" + String(repeating: "A", count: 65_540)))
    XCTAssertThrowsError(try AvatarImages.open(Data()))
  }
}
