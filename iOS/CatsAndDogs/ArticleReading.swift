import SwiftUI

/// A position is the number of newline-delimited paragraphs preceding a media item.
/// Combine adjacent paragraphs so even a 20,000 character article needs at most
/// one more selectable text view than it has inline attachments.
enum ArticleBlock: Equatable {
  case prose(String)
  case attachment(Int)

  static func ordered(text: String, mediaCount: Int, positions: [Int]?) -> [Self] {
    guard mediaCount > 0 else { return text.isEmpty ? [] : [.prose(text)] }
    let paragraphs = text.components(separatedBy: "\n")
    let anchors = positions ?? []
    var groups: [Int: [Int]] = [:]
    for index in 0..<mediaCount {
      let requested = index < anchors.count ? anchors[index] : paragraphs.count
      groups[min(paragraphs.count, max(0, requested)), default: []].append(index)
    }

    var result: [Self] = []
    var start = 0
    func appendText(to end: Int) {
      let part = paragraphs[start..<end].joined(separator: "\n")
      if !part.isEmpty { result.append(.prose(part)) }
      start = end
    }
    for boundary in groups.keys.sorted() {
      appendText(to: boundary)
      for index in groups[boundary] ?? [] { result.append(.attachment(index)) }
    }
    appendText(to: paragraphs.count)
    return result
  }
}

extension Post {
  // A repost may itself count as a short post while its source is an article.
  var displaysArticle: Bool { kind == "long" || articleTitle?.trimmed.isEmpty == false }

  /// One translation toggle covers the header and the visible prose. The timeline
  /// never sends hidden article text through the device translator.
  func readingSource(expanded: Bool = false) -> String {
    guard let articleTitle, let articleLead else { return text }
    return [articleTitle, articleLead, expanded ? text : nil].compactMap { $0 }.joined(separator: "\n")
  }
}

extension PostBodyView {
  static func reading(_ post: Post, display: String, expanded: Bool = false, timeline: Bool = false) -> Self {
    var view = Self(
      text: display, media: post.displayMedia.map(PostBodyMedia.remote),
      layout: post.layout ?? "grid", placement: post.placement ?? "after",
      kind: post.displaysArticle ? "long" : "standard", expanded: expanded,
      articleTitle: post.articleTitle, articleLead: post.articleLead, mediaParagraphs: post.mediaParagraphs)
    view.source = post
    view.timeline = timeline
    guard let title = post.articleTitle, let lead = post.articleLead else { return view }

    // TranslationParts retains the line separators. Fall back to the original
    // fields if the system introduces line breaks that could displace an image.
    let titleEnd = title.components(separatedBy: "\n").count
    let leadEnd = titleEnd + lead.components(separatedBy: "\n").count
    let lines = display.components(separatedBy: "\n")
    if lines.count == leadEnd + (expanded ? post.text.components(separatedBy: "\n").count : 0) {
      view.articleTitle = lines[..<titleEnd].joined(separator: "\n")
      view.articleLead = lines[titleEnd..<leadEnd].joined(separator: "\n")
      view.text = lines[leadEnd...].joined(separator: "\n")
    } else {
      view.text = expanded ? post.text : ""
    }
    return view
  }
}
