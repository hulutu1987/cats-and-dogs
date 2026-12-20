import CryptoKit
import Foundation

struct CommentDraft: Codable {
  var text = ""
  var audio: Data?
  var parentID: String?
  var parentName: String?
  var requestID = UUID().uuidString
}
struct Drafts: Codable {
  var post = PostDraft()
  var videoAttachment: String?
  var comments: [String: CommentDraft] = [:]
}
/// Only locally authored drafts are written. Remote posts, author profiles and media remain in memory.
final class DraftVault {
  private let queue = DispatchQueue(label: "catsdogs.drafts", qos: .utility)
  private let folder: URL
  private var recentVideo: (token: String, bytes: Data, filename: String)?
  init() {
    folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("drafts-v1", isDirectory: true)
  }
  private func file(_ token: String) -> URL {
    let digest = SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    return folder.appendingPathComponent(digest)
  }
  func read(token: String) -> Drafts {
    queue.sync {
      guard let data = try? Data(contentsOf: file(token)),
        var result = try? PropertyListDecoder().decode(Drafts.self, from: data)
      else { return Drafts() }
      if let attachment = result.videoAttachment,
        attachment.hasPrefix(file(token).lastPathComponent + ".video."), !attachment.contains("/")
      {
        result.post.video = try? Data(
          contentsOf: folder.appendingPathComponent(attachment), options: .mappedIfSafe)
        if let bytes = result.post.video { recentVideo = (token, bytes, attachment) }
      }
      return result
    }
  }
  func save(_ snapshot: Drafts, token: String) {
    queue.async { [self] in
      do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var url = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        let manifest = file(token)
        var stored = snapshot
        var selected: String?
        if let bytes = stored.post.video {
          if let cached = recentVideo, cached.token == token, cached.bytes == bytes {
            selected = cached.filename
          } else {
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            selected = manifest.lastPathComponent + ".video." + digest
          }
          if let selected {
            let videoURL = folder.appendingPathComponent(selected)
            if !FileManager.default.fileExists(atPath: videoURL.path) {
              try bytes.write(to: videoURL, options: [.atomic, .completeFileProtection])
            }
            recentVideo = (token, bytes, selected)
          }
          stored.post.video = nil
        }
        stored.videoAttachment = selected
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(stored).write(to: manifest, options: [.atomic, .completeFileProtection])
        removeUnusedVideo(token: token, keeping: selected)
      } catch { /* The live draft remains available if storage is full or the device is locked. */
      }
    }
  }
  private func removeUnusedVideo(token: String, keeping: String?) {
    let prefix = file(token).lastPathComponent + ".video."
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    for name in names where name.hasPrefix(prefix) && name != keeping {
      try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
    }
    if recentVideo?.token == token, keeping == nil { recentVideo = nil }
  }
  func erase(token: String) {
    queue.async { [self] in
      try? FileManager.default.removeItem(at: file(token))
      removeUnusedVideo(token: token, keeping: nil)
    }
  }
}
