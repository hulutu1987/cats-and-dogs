import Photos
import SwiftUI

/// A repost never transfers the rights to its source attachment.
struct MediaCredit: Equatable {
  let authorID: String
  let name: String
  let created: Double

  init?(_ post: Post) {
    if post.originalId != nil {
      guard let id = post.originalAuthorId, let author = post.originalAuthorName,
            let date = post.originalCreatedAt else { return nil }
      authorID = id
      name = author.trimmed
      created = date
    } else {
      authorID = post.authorId
      name = post.authorName.trimmed
      created = post.createdAt
    }
    guard !authorID.isEmpty, !name.isEmpty, created.isFinite, created > 0 else { return nil }
  }

  func choices(for kind: String, viewer: String?) -> [PostDownload] {
    guard let viewer, !viewer.isEmpty else { return [] }
    let owns = viewer == authorID
    switch kind {
    case "image": return owns ? [.originalPhoto, .creditedPhoto] : [.creditedPhoto]
    case "video": return owns ? [.video] : []
    default: return []
    }
  }

  static func date(_ seconds: Double, zone: TimeZone = .autoupdatingCurrent) -> String {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.calendar = Calendar(identifier: .gregorian)
    format.timeZone = zone
    format.dateFormat = "yyyy-MM-dd HH:mm"
    return format.string(from: Date(timeIntervalSince1970: seconds))
  }

  /// Draw on the output canvas after cropping, so even a portrait cover in a wide card retains the stamp.
  func stamp(in size: CGSize) {
    let unit = min(size.width, size.height)
    guard unit > 0 else { return }
    let pad = unit * 0.018
    let xSpace = unit * 0.019
    let ySpace = unit * 0.012
    let author = ("@" + name.components(separatedBy: .newlines).joined(separator: " ")) as NSString
    let time = Self.date(created) as NSString
    let nameFont = UIFont.systemFont(ofSize: unit * 0.034, weight: .semibold)
    let timeFont = UIFont.monospacedDigitSystemFont(ofSize: unit * 0.026, weight: .medium)
    let available = size.width * 0.75 - 2 * xSpace
    let nameWidth = author.size(withAttributes: [.font: nameFont]).width
    let fitted = nameFont.withSize(nameFont.pointSize * min(1, available / max(1, nameWidth)))
    let width = min(available, max(nameWidth, time.size(withAttributes: [.font: timeFont]).width)) + 2 * xSpace
    let height = nameFont.lineHeight + timeFont.lineHeight + 2 * ySpace
    let rect = CGRect(x: size.width - width - pad, y: pad, width: width, height: height)
    UIColor.black.withAlphaComponent(0.6).setFill()
    UIBezierPath(roundedRect: rect, cornerRadius: unit * 0.019).fill()
    let writing = rect.insetBy(dx: xSpace, dy: ySpace)
    func line(_ text: NSString, _ font: UIFont, y: CGFloat) {
      let x = writing.maxX - text.size(withAttributes: [.font: font]).width
      text.draw(at: CGPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: UIColor.white])
    }
    line(author, fitted, y: writing.minY + (nameFont.lineHeight - fitted.lineHeight) * 0.5)
    line(time, timeFont, y: writing.minY + nameFont.lineHeight)
  }

  func watermarked(_ photo: UIImage, cropTo size: CGSize? = nil) -> UIImage {
    let size = size ?? CGSize(width: photo.size.width * photo.scale, height: photo.size.height * photo.scale)
    let ratio = max(size.width / photo.size.width, size.height / photo.size.height)
    let canvas = CGRect(x: (size.width - photo.size.width * ratio) * 0.5,
                        y: (size.height - photo.size.height * ratio) * 0.5,
                        width: photo.size.width * ratio, height: photo.size.height * ratio)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.preferredRange = .standard
    return UIGraphicsImageRenderer(size: size, format: format).image { _ in
      photo.draw(in: canvas)
      stamp(in: size)
    }
  }
}

enum PostDownload: String, Identifiable {
  case originalPhoto, creditedPhoto, video
  var id: String { rawValue }
  var title: String {
    switch self {
    case .originalPhoto: "下载原图（无水印）"
    case .creditedPhoto: "下载图片（带水印）"
    case .video: "下载视频"
    }
  }

  /// Never serve the original bytes as a fallback when rendering a watermark fails.
  func export(_ data: Data, credit: MediaCredit, kind: String, viewer: String) throws -> Data {
    guard credit.choices(for: kind, viewer: viewer).contains(self) else {
      throw Issue(message: "你不能下载这份原文件。")
    }
    if self != .creditedPhoto { return data }
    let image = try decodeImage(data, maximum: 4096)
    guard let encoded = credit.watermarked(image).pngData() else {
      throw Issue(message: "未能添加水印，请重试。")
    }
    return encoded
  }

  @MainActor func save(_ attachment: PostAttachment, from post: Post, store: Store) async throws {
    let stale = Issue(message: "帖子已更改或无法访问，请重新打开帖子。")
    guard let viewer = store.me?.id, store.remoteContentReady,
          let credit = MediaCredit(post), credit.choices(for: attachment.kind, viewer: viewer).contains(self)
    else { throw stale }
    let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
    guard status == .authorized || status == .limited else {
      throw Issue(message: "请在系统设置中允许 cats&dogs 向相册添加照片和视频。")
    }
    func verifySession() throws {
      try Task.checkCancellation()
      guard store.me?.id == viewer, store.remoteContentReady else { throw stale }
    }
    try verifySession()
    let bytes = try await store.api.bytes(path: attachment.path)
    try verifySession()
    let current: Post = try await store.api.call("posts/" + post.id)
    try verifySession()
    guard current.id == post.id, current.originalId == post.originalId,
          let confirmed = MediaCredit(current), confirmed.authorID == credit.authorID,
          current.displayMedia.contains(where: {
            $0.id == attachment.id && $0.kind == attachment.kind && $0.path == attachment.path
          }) else { throw stale }
    let (photo, movie) = try await Task.detached(priority: .userInitiated) { () -> (Data?, URL?) in
      let data = try export(bytes, credit: confirmed, kind: attachment.kind, viewer: viewer)
      guard self == .video else { return (data, nil) }
      // Photos imports a movie from a file with the matching container extension.
      let quickTime = data.count >= 12 && data[8..<12] == Data("qt  ".utf8)
      return (nil, try LocalMedia.temporary(data, suffix: quickTime ? "mov" : "mp4"))
    }.value
    defer { if let movie { try? FileManager.default.removeItem(at: movie) } }
    try verifySession()
    try await PHPhotoLibrary.shared().performChanges {
      let asset = PHAssetCreationRequest.forAsset()
      if let movie { asset.addResource(with: .video, fileURL: movie, options: nil) }
      if let photo { asset.addResource(with: .photo, data: photo, options: nil) }
    }
  }
}

/// A gallery supplies the long-press trigger, a video supplies an explicit button.
struct DownloadAction<Content: View>: View {
  let post: Post
  let attachment: PostAttachment
  let content: (@escaping () -> Void) -> Content
  @EnvironmentObject private var store: Store
  @State private var choicesShown = false
  @State private var operation: PostDownload?
  @State private var note = ""
  @State private var problem = ""

  private var choices: [PostDownload] {
    MediaCredit(post)?.choices(for: attachment.kind, viewer: store.me?.id) ?? []
  }

  var body: some View {
    content {
      guard !choices.isEmpty, operation == nil else { return }
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      if choices == [.video] { operation = .video }
      else { choicesShown = true }
    }
    .confirmationDialog("下载图片", isPresented: $choicesShown) {
      ForEach(choices) { choice in
        Button(choice.title) { operation = choice }
          .accessibilityIdentifier("save-" + choice.id)
      }
      Button("取消", role: .cancel) {}
    }
    .overlay(alignment: .center) {
      if operation != nil || !note.isEmpty {
        HStack {
          if operation != nil { ProgressView().tint(.white) }
          else { Image(systemName: "checkmark.circle.fill") }
          Text(operation != nil ? "正在保存…" : note)
        }
        .font(.subheadline).foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.black.opacity(0.8), in: Capsule())
        .allowsHitTesting(false)
      }
    }
    .alert("无法保存", isPresented: Binding(get: { !problem.isEmpty }, set: { if !$0 { problem = "" } })) {
      Button("好", role: .cancel) {}
    } message: { Text(problem) }
    .task(id: operation) {
      guard let action = operation else { return }
      defer { operation = nil }
      do {
        try await action.save(attachment, from: post, store: store)
        try Task.checkCancellation()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        note = "已保存到相册"
        UIAccessibility.post(notification: .announcement, argument: note)
      } catch { if !Task.isCancelled { problem = userMessage(error) } }
    }
    .task(id: note) {
      if !note.isEmpty {
        try? await Task.sleep(for: .seconds(2))
        if !Task.isCancelled { note = "" }
      }
    }
  }
}
