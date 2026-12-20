import ImageIO
import UIKit
import UniformTypeIdentifiers

enum AvatarImages {
  static let pixels = 256
  static let byteLimit = 49_152
  static let prefix = "jpeg:"
  static let cats = (1...10).map { String(format: "cat_%02d", $0) }
  static let dogs = (1...10).map { String(format: "dog_%02d", $0) }

  static func isPreset(_ value: String) -> Bool {
    value.utf8.count == 6 && (cats.contains(value) || dogs.contains(value))
  }

  static func label(_ value: String) -> String {
    if let index = cats.firstIndex(of: value) { return "猫猫 \(index + 1)" }
    if let index = dogs.firstIndex(of: value) { return "狗狗 \(index + 1)" }
    return value.hasPrefix(prefix) ? "自定义照片" : "默认头像"
  }

  @MainActor private static let cache: NSCache<NSString, UIImage> = {
    let cache = NSCache<NSString, UIImage>()
    cache.countLimit = 48
    cache.totalCostLimit = 12 * 1024 * 1024
    return cache
  }()

  @MainActor static func clearCache() { cache.removeAllObjects() }

  // Bound both the compressed payload and decoded size before any full bitmap
  // allocation. Older accounts and unsupported values keep their initial.
  @MainActor static func photo(_ value: String) -> UIImage? {
    guard value.hasPrefix(prefix), value.utf8.count <= prefix.count + byteLimit / 3 * 4 else { return nil }
    if let image = cache.object(forKey: value as NSString) { return image }
    guard let raw = Data(base64Encoded: String(value.dropFirst(prefix.count))), raw.count <= byteLimit,
          let source = CGImageSourceCreateWithData(raw as CFData, nil),
          CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
          CGImageSourceGetCount(source) == 1,
          let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          info[kCGImagePropertyPixelWidth] as? Int == pixels, info[kCGImagePropertyPixelHeight] as? Int == pixels,
          let image = try? decodeImage(raw, maximum: pixels), image.cgImage?.width == pixels,
          image.cgImage?.height == pixels else { return nil }
    cache.setObject(image, forKey: value as NSString, cost: pixels * pixels * 4)
    return image
  }

  static func open(_ raw: Data) throws -> CGImage {
    guard raw.count <= 64 * 1024 * 1024, let source = CGImageSourceCreateWithData(raw as CFData, nil) else {
      throw Issue(message: "无法打开，请选择不超过 64 MiB 的照片。")
    }
    try checkBeforeImageConversion(source, raw: raw)
    guard CGImageSourceGetCount(source) == 1, let image = try decodeImage(raw, maximum: 2048).cgImage else {
      throw Issue(message: "请选择一张静态照片。")
    }
    return image
  }
}

// The crop stays in the oriented image's unit coordinates. Moving or resizing
// the device therefore never changes which pixels are sent to the service.
struct AvatarCrop: Equatable {
  var center = CGPoint(x: 0.5, y: 0.5)
  var zoom: CGFloat = 1
  var turns = 0

  func square(in bounds: CGRect) -> CGRect {
    let side = min(bounds.width, bounds.height) / min(4, max(1, zoom))
    let x = bounds.minX + center.x * bounds.width - side / 2
    let y = bounds.minY + center.y * bounds.height - side / 2
    return CGRect(x: min(max(x, bounds.minX), bounds.maxX - side),
                  y: min(max(y, bounds.minY), bounds.maxY - side), width: side, height: side)
  }

  mutating func constrain(to size: CGSize) {
    guard size.width > 0, size.height > 0 else { return }
    zoom = min(4, max(1, zoom))
    let rect = square(in: CGRect(origin: .zero, size: size))
    center = CGPoint(x: rect.midX / size.width, y: rect.midY / size.height)
  }

  mutating func rotate() {
    turns = (turns + 1) % 4
    center = CGPoint(x: 1 - center.y, y: center.x)
  }

  func oriented(_ image: CGImage) throws -> CGImage {
    turns == 0 ? image : try PhotoAdjustment(turns: turns).render(image, preview: true)
  }

  // Input is the already oriented preview. Only the re-rendered square leaves
  // the device. Drawing onto an opaque sRGB bitmap flattens transparent pixels.
  func export(_ image: CGImage) throws -> String {
    let pixels = AvatarImages.pixels
    let rect = square(in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let side = max(1, rect.width.rounded())
    let clipped = CGRect(x: min(rect.minX.rounded(), CGFloat(image.width) - side),
                         y: min(rect.minY.rounded(), CGFloat(image.height) - side), width: side, height: side)
    let failure = Issue(message: "无法生成头像，请重新选择照片。")
    guard let crop = image.cropping(to: clipped), let color = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: color, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw failure }
    let target = CGRect(x: 0, y: 0, width: pixels, height: pixels)
    context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    context.fill(target)
    context.interpolationQuality = .high
    context.draw(crop, in: target)
    guard let output = context.makeImage() else { throw failure }
    let encoded = UIImage(cgImage: output)
    for quality: CGFloat in [0.9, 0.8, 0.68, 0.5, 0.32] {
      if let jpeg = encoded.jpegData(compressionQuality: quality),
         let clean = Self.imageOnly(jpeg), clean.count <= AvatarImages.byteLimit {
        return AvatarImages.prefix + clean.base64EncodedString()
      }
    }
    throw failure
  }

  // ImageIO can attach a new ICC profile or EXIF block even after rendering.
  // Strip optional metadata from our own baseline JPEG, preserving its scan.
  private static func imageOnly(_ encoded: Data) -> Data? {
    guard encoded.starts(with: [0xff, 0xd8]) else { return nil }
    var jpeg = Data([0xff, 0xd8])
    var cursor = 2
    while cursor + 4 <= encoded.count && encoded[cursor] == 0xff {
      let marker = encoded[cursor + 1]
      if marker == 0xda {
        jpeg.append(encoded[cursor...])
        return jpeg
      }
      let length = Int(encoded[cursor + 2]) * 256 + Int(encoded[cursor + 3])
      let end = cursor + 2 + length
      guard length >= 2, end <= encoded.count else { return nil }
      if !(0xe1...0xef).contains(marker) && marker != 0xfe {
        jpeg.append(encoded[cursor..<end])
      }
      cursor = end
    }
    return nil
  }
}
