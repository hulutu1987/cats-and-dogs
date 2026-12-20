import Foundation

/// Keep the public list authoritative. Suggestions can change its order for
/// discovery, but can never supply new topics or a different heat score.
struct SearchTopics {
  let hot: [Trend]
  let personal: [Trend]

  init(_ snapshot: TrendSnapshot?) {
    var seen = Set<String>()
    let visible = (snapshot?.items ?? []).filter {
      !$0.topic.trimmed.isEmpty && $0.score.isFinite && $0.score >= 0 && seen.insert(Self.key($0.topic)).inserted
    }
    let byName = Dictionary(uniqueKeysWithValues: visible.map { (Self.key($0.topic), $0) })
    let proposed = (snapshot?.searchSuggestions ?? []).compactMap { byName[Self.key($0.topic)] }
    seen.removeAll()
    hot = visible
    personal = (proposed + visible).filter { seen.insert($0.topic).inserted }
  }

  func placeholder(fits: (String) -> Bool = { _ in true }) -> String {
    guard let first = personal.first else { return "搜索帖子" }
    let heat = first.score.formatted(.number.precision(.fractionLength(0...1)))
    let suffix = "# · 热度 " + heat
    let full = "#" + first.topic + suffix
    if fits(full) { return full }
    // Shorten only the label, keeping the real heat and the full tap target.
    var name = first.topic.prefix(14)
    while !name.isEmpty {
      let candidate = "#" + name + "…" + suffix
      if fits(candidate) { return String(candidate) }
      name = name.dropLast()
    }
    return full
  }

  func matches(_ query: String) -> [Trend] {
    let terms = Self.terms(query)
    guard !terms.isEmpty else { return [] }
    guard query.trimmed.unicodeScalars.count <= 120 else { return [] }
    var candidates = [(topic: Trend, cost: Int)]()
    for topic in personal {
      let field = Self.terms(topic.topic).joined()
      var cost = 0
      var matches = true
      for term in terms {
        guard let penalty = Self.penalty(term, in: field) else { matches = false; break }
        cost += penalty
      }
      if matches { candidates.append((topic, cost)) }
    }
    // Swift's stable sort keeps the personal order for equally close matches.
    return candidates.sorted { $0.cost < $1.cost }.prefix(3).map(\.topic)
  }

  private static func key(_ text: String) -> String {
    terms(text).joined(separator: " ")
  }

  // Also used to distinguish a blank search, including an unfinished hashtag.
  static func terms(_ text: String) -> [String] {
    text.precomposedStringWithCompatibilityMapping.lowercased()
      .replacingOccurrences(of: "#", with: "")
      .split(whereSeparator: \.isWhitespace).map(String.init)
  }

  private static func penalty(_ term: String, in field: String) -> Int? {
    if term == field { return 0 }
    if field.contains(term) { return 1 }
    let needle = Array(term.unicodeScalars), text = Array(field.unicodeScalars)
    guard needle.count >= 2, text.count + 1 >= needle.count else { return nil }
    for start in text.indices where text[start] == needle[0] {
      var matched = 1
      for i in (start + 1)..<min(text.count, start + needle.count + 2) {
        if text[i] == needle[matched] { matched += 1 }
        if matched == needle.count { return 2 }
      }
    }
    guard needle.count >= 4 else { return nil }
    // Edit distance to any substring. Cost zero for skipping the leading text.
    var row = Array(0...needle.count)
    for character in text {
      var next = [0]
      for i in needle.indices {
        next.append(min(row[i + 1] + 1, next[i] + 1, row[i] + (character == needle[i] ? 0 : 1)))
      }
      if next[needle.count] <= 1 { return 3 }
      row = next
    }
    return nil
  }
}
