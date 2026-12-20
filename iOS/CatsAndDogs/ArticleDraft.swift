import Foundation

extension EditorDraft {
  var isArticle: Bool { kind == "long" && !isRepost }
  var cover: EditorAttachment? {
    guard isArticle, let coverID else { return nil }
    return attachments.first { $0.id == coverID && $0.kind == "image" }
  }
  var paragraphs: [String] { text.trimmed.components(separatedBy: "\n") }
  func insertionPoint(at offset: Int?) -> Int? {
    guard isArticle, let offset, !text.trimmed.isEmpty else { return nil }
    let trimmed = text.trimmed
    let leading = (text as NSString).range(of: trimmed).location
    let cut = max(0, offset - leading)
    guard cut < trimmed.utf16.count else { return nil }
    guard cut > 0 else { return 0 }
    let before = (trimmed as NSString).substring(to: cut)
    return before.components(separatedBy: "\n").count - (before.hasSuffix("\n") ? 1 : 0)
  }

  mutating func useAsCover(_ id: String) {
    guard isArticle, !submitted,
          let i = attachments.firstIndex(where: { $0.id == id && $0.kind == "image" && !$0.isGenerated }) else { return }
    var item = attachments.remove(at: i)
    item.afterParagraph = nil
    attachments.insert(item, at: 0)
    coverID = id
  }
  var availableSlots: Int { max(0, 9 - attachments.count - (isArticle && cover == nil ? 1 : 0)) }
  var inlineMedia: [EditorAttachment] {
    guard isArticle else { return attachments }
    let end = paragraphs.count
    let key = cover?.id
    return attachments.filter { $0.id != key }.sorted {
      min(end, $0.afterParagraph ?? end) < min(end, $1.afterParagraph ?? end)
    }
  }
  var orderedMedia: [EditorAttachment] { (cover.map { [$0] } ?? []) + inlineMedia }
  var mediaParagraphs: [Int] {
    let end = paragraphs.count
    return inlineMedia.map { min(end, max(0, $0.afterParagraph ?? end)) }
  }
  var articleIssue: String? {
    guard isArticle, !submitted else { return nil }
    guard cover != nil else { return "请添加长文封面。" }
    guard let title = articleTitle?.trimmed, !title.isEmpty else { return "请填写长文标题。" }
    guard !title.contains(where: \.isNewline) else { return "标题请写在一行内。" }
    guard title.unicodeScalars.count <= 80 else { return "标题最多 80 字。" }
    guard let lead = articleLead?.trimmed, !lead.isEmpty else { return "请填写前文。" }
    guard lead.unicodeScalars.count <= 240 else { return "前文最多 240 字。" }
    return text.trimmed.isEmpty ? "请填写正文。" : nil
  }
  var wireLayout: String { isArticle ? "stack" : layout }
  var wirePlacement: String { isArticle ? "after" : placement }
  var shortLayout: String {
    switch layout {
    case "grid4", "grid6", "grid9", "horizontal": return layout
    default: return "grid4"
    }
  }

  mutating func changeKind(_ value: String) {
    guard !isRepost, !submitted, postID == nil, ["standard", "long"].contains(value) else { return }
    kind = value
    if isArticle && cover == nil && attachments.count == 9 {
      coverID = attachments.first(where: { $0.kind == "image" })?.id
    }
  }

  // Preserve the target paragraph slots during drag and drop. Cover stays separate.
  mutating func moveMedia(_ source: String, to target: String) {
    var body = inlineMedia
    guard !submitted, source != target, let from = body.firstIndex(where: { $0.id == source }),
          let to = body.firstIndex(where: { $0.id == target }) else { return }
    let positions = body.map(\.afterParagraph)
    body.insert(body.remove(at: from), at: to)
    if isArticle {
      for i in body.indices { body[i].afterParagraph = positions[i] }
    } else if layout == "stack" || layout == "grid" { layout = shortLayout }
    attachments = (cover.map { [$0] } ?? []) + body
  }

  mutating func place(_ item: String, after paragraph: Int?) {
    guard isArticle, !submitted, item != coverID, let i = attachments.firstIndex(where: { $0.id == item }) else { return }
    attachments[i].afterParagraph = paragraph.map { min(max(0, $0), paragraphs.count) }
    attachments = orderedMedia
  }
}
