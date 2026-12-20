import UIKit

extension Post {
  var allowsExternalSharing: Bool {
    !id.isEmpty && visibility == "public" && (moderationStatus == nil || moderationStatus == "published")
      && !containsGeneratedMedia && (originalId == nil || originalAuthorName?.isEmpty == false)
  }
}

private struct PublicPostLink: Decodable { let url: String }

extension Store {
  @MainActor func publicPostURL(for post: Post, card: UIImage) async throws -> URL {
    let owner = me?.id
    guard owner != nil, remoteContentReady, post.allowsExternalSharing else {
      throw Issue(message: "仅可分享已公开的贴文。")
    }
    var fields: [String: Any] = ["version": post.version ?? 1]
    if post.displayMedia.contains(where: { $0.kind == "image" }) {
      if let preview = Self.cardPreview(card) { fields["cover"] = preview }
    }
    let address: PublicPostLink = try await api.call("posts/" + post.id + "/share-link", "POST", fields)
    guard owner == me?.id, remoteContentReady else { throw CancellationError() }
    #if CATS_DOGS_PUBLIC
    let origin = URL(string: "https://catsdogs-example.web.app")!
    #else
    let origin = api.base
    #endif
    guard let target = URL(string: address.url, relativeTo: origin)?.absoluteURL,
          target.scheme == origin.scheme, target.host == origin.host, target.port == origin.port,
          target.user == nil, target.password == nil, target.query == nil, target.fragment == nil,
          target.path.range(of: "^/p/[a-zA-Z0-9_-]{32,64}$", options: .regularExpression) != nil else {
      throw Issue(message: "分享地址无效，请重试。")
    }
    return target
  }

  // Only reduce the composed card. Never use original media bytes for a web preview.
  private static func cardPreview(_ card: UIImage) -> String? {
    guard card.size.width > 0, card.size.height > 0 else { return nil }
    for side: CGFloat in [900, 640, 420] {
      let scale = side / max(card.size.width, card.size.height)
      let size = CGSize(width: card.size.width * scale, height: card.size.height * scale)
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      format.opaque = true
      let preview = UIGraphicsImageRenderer(size: size, format: format).image { _ in
        card.draw(in: CGRect(origin: .zero, size: size))
      }
      if let data = preview.jpegData(compressionQuality: 0.77), data.count <= 131_072 {
        return data.base64EncodedString()
      }
    }
    return nil
  }
}
