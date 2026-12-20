import CoreImage
import ImageIO
import UIKit

struct PhotoAdjustment: Equatable {
  static let uncropped = CGRect(x: 0, y: 0, width: 1, height: 1)
  var crop = uncropped
  var turns = 0
  var mirrored = false
  var brightness = 0.0

  mutating func rotate() {
    turns = (turns + (mirrored ? 3 : 1)) % 4
    crop = CGRect(x: 1 - crop.maxY, y: crop.minX, width: crop.height, height: crop.width)
  }

  mutating func mirror() {
    mirrored.toggle()
    crop.origin.x = 1 - crop.maxX
  }

  mutating func fit(_ ratio: CGFloat?, image: CGSize) {
    guard let ratio, ratio > 0, image.width > 0, image.height > 0 else { crop = Self.uncropped; return }
    let relative = ratio * image.height / image.width
    let w = min(1, relative), h = min(1, 1 / relative)
    crop = CGRect(x: (1 - w) / 2, y: (1 - h) / 2, width: w, height: h)
  }

  static func open(_ raw: Data) throws -> CGImage {
    guard let source = CGImageSourceCreateWithData(raw as CFData, nil) else { throw Issue(message: "无法读取原图。") }
    try checkBeforeImageConversion(source, raw: raw)
    guard CGImageSourceGetCount(source) == 1 else { throw Issue(message: "请使用静态照片进行编辑。") }
    guard let bitmap = try decodeImage(raw, maximum: 3072).cgImage else { throw Issue(message: "无法解码原图。") }
    return bitmap
  }

  // Match the editor's top-left crop coordinates to Core Image's bottom-left coordinate system.
  func render(_ source: CGImage, preview: Bool = false) throws -> CGImage {
    let orientation: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
    var image = CIImage(cgImage: source).oriented(orientation[turns])
    if mirrored { image = image.oriented(.upMirrored) }
    if !preview && brightness != 0 {
      image = image.applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: brightness])
    }
    let extent = image.extent
    var output = extent
    if !preview {
      // Round dimensions once. CGRect.integral can expand only one side of a square crop by a pixel.
      let width = min(extent.width, max(1, (crop.width * extent.width).rounded()))
      let height = min(extent.height, max(1, (crop.height * extent.height).rounded()))
      let x = extent.minX + (crop.minX * extent.width).rounded()
      let y = extent.minY + ((1 - crop.maxY) * extent.height).rounded()
      output = CGRect(x: min(extent.maxX - width, max(extent.minX, x)),
                      y: min(extent.maxY - height, max(extent.minY, y)), width: width, height: height)
    }
    guard output.width >= 1, output.height >= 1,
          let result = Self.context.createCGImage(image, from: output) else { throw Issue(message: "无法生成图片，请调整裁剪范围。") }
    return result
  }

  private static let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
  func export(_ source: CGImage) throws -> Data {
    let image = UIImage(cgImage: try render(source))
    if let png = image.pngData(), png.count <= 4 * 1024 * 1024 { return png }
    for quality in [0.92, 0.82, 0.70] {
      if let jpeg = image.jpegData(compressionQuality: quality), jpeg.count <= 4 * 1024 * 1024 { return jpeg }
    }
    throw Issue(message: "图片超过 4 MiB，请裁剪后再试。")
  }
}
