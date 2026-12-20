// Local upload validation and a small, orientation-correct video preview on macOS.
import AVFoundation
import Foundation
import ImageIO

func invalid() -> Never { exit(2) }
func fourCC(_ value: FourCharCode) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    return String(decoding: bytes, as: UTF8.self)
}

guard CommandLine.arguments.count == 4 else { invalid() }
let asset = AVURLAsset(
    url: URL(fileURLWithPath: CommandLine.arguments[2]),
    options: [AVURLAssetPreferPreciseDurationAndTimingKey: true, AVURLAssetReferenceRestrictionsKey: 0xffff])
let duration = asset.duration.seconds
guard duration.isFinite, duration > 0, duration <= 60, asset.isReadable, !asset.hasProtectedContent else { invalid() }
let videos = asset.tracks(withMediaType: .video)
let audio = asset.tracks(withMediaType: .audio)
if CommandLine.arguments[1] == "video" {
    guard videos.count == 1, let video = videos.first,
          let raw = video.formatDescriptions.first else { invalid() }
    let format = raw as! CMVideoFormatDescription
    let size = CMVideoFormatDescriptionGetDimensions(format)
    guard size.width > 0, size.height > 0, max(size.width, size.height) <= 4096,
          Int64(size.width) * Int64(size.height) <= 4096 * 2160,
          ["avc1", "avc3", "hvc1", "hev1"].contains(fourCC(CMFormatDescriptionGetMediaSubType(format))) else { invalid() }
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 720, height: 720)
    guard let frame = try? generator.copyCGImage(at: CMTime(seconds:min(0.1, duration / 4), preferredTimescale:600), actualTime:nil),
          let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath:CommandLine.arguments[3]) as CFURL,
                                                   "public.jpeg" as CFString, 1, nil) else { invalid() }
    CGImageDestinationAddImage(out, frame, [kCGImageDestinationLossyCompressionQuality:0.78] as CFDictionary)
    guard CGImageDestinationFinalize(out) else { invalid() }
} else {
    guard videos.isEmpty, audio.count == 1, let track = audio.first,
          let raw = track.formatDescriptions.first else { invalid() }
    let format = raw as! CMAudioFormatDescription
    let codec = fourCC(CMFormatDescriptionGetMediaSubType(format))
    guard ["aac ", "aach", "aacp", "mp4a"].contains(codec), let reader = try? AVAssetReader(asset:asset) else { invalid() }
    let out = AVAssetReaderTrackOutput(track:track,outputSettings:[AVFormatIDKey:kAudioFormatLinearPCM])
    guard reader.canAdd(out) else { invalid() }
    reader.add(out)
    guard reader.startReading(), let sample = out.copyNextSampleBuffer(), CMSampleBufferGetNumSamples(sample)>0 else { invalid() }
    reader.cancelReading()
}
print(duration)
