import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

func checkBeforeImageConversion(_ source: CGImageSource, raw: Data) throws {
    // Re-encoding can discard XMP or break a signed manifest. Small JPEG/PNG
    // originals and all videos go to the service without client conversion.
    if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) {
        var generated = false
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { _, tag in
            guard CGImageMetadataTagCopyNamespace(tag) as String? == kCGImageMetadataNamespaceIPTCExtension as String,
                  CGImageMetadataTagCopyName(tag) as String? == "DigitalSourceType",
                  let value = CGImageMetadataTagCopyValue(tag) as? String else { return true }
            let code = value.trimmingCharacters(in: .whitespacesAndNewlines)
            for scheme in ["http", "https"] {
                let base = scheme + "://cv.iptc.org/newscodes/digitalsourcetype/"
                if code == base + "trainedAlgorithmicMedia" || code == base + "compositeWithTrainedAlgorithmicMedia" {
                    generated = true
                    return false
                }
            }
            return true
        }
        if generated { throw Issue(message: "这张图片的来源声明含 AI 生成内容，请换一张原创图片。") }
    }
    // C2PA manifest store JUMBF content type. Never infer AI from a signature alone.
    let manifestStore = Data([0x63,0x32,0x70,0x61,0x00,0x11,0x00,0x10,0x80,0x00,0x00,0xaa,0x00,0x38,0x9b,0x71])
    if raw.range(of: manifestStore) != nil {
        throw Issue(message: "转码会破坏这张图片的签名凭据。请选择保留原始凭据的 JPEG 或 PNG 原件（不超过 4 MiB）。")
    }
}

func preparedPhoto(_ raw: Data) throws -> Data {
    guard let source = CGImageSourceCreateWithData(raw as CFData, nil), let type = CGImageSourceGetType(source) as String? else { throw Issue(message: "无法读取图片。") }
    if raw.count <= 4 * 1024 * 1024, type == UTType.jpeg.identifier || type == UTType.png.identifier { return raw }
    try checkBeforeImageConversion(source, raw: raw)
    let image = try decodeImage(raw, maximum: 1600)
    guard let jpeg = image.jpegData(compressionQuality: 0.76), jpeg.count <= 4 * 1024 * 1024 else {
        throw Issue(message: "图片过大，请换一张图片。")
    }
    return jpeg
}
struct CameraView: UIViewControllerRepresentable {
    let completion: (UIImage?) -> Void
    func makeCoordinator() -> Delegate { Delegate(completion: completion) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    final class Delegate: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let completion: (UIImage?) -> Void
        init(completion: @escaping (UIImage?) -> Void) { self.completion = completion }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { completion(nil) }
        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            completion(info[.originalImage] as? UIImage)
        }
    }
}
