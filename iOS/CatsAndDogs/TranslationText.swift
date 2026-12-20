import NaturalLanguage
import SwiftUI
import Translation

/// Preserve the spelling and position of literals in both the timeline and the editor.
struct TranslationParts {
  private struct Piece {
    let value: String
    let translate: Bool
  }
  private static let tokens = try! NSRegularExpression(pattern: [
    #"^[ \t]*(?:#{1,3}|>|[-*]|[0-9]{1,6}\.)[ \t]+|\*\*"#,
    #"(?i:https?://|www\.)[^\s<>"“”《》，。！？、]+"#,
    #"(?<![a-zA-Z0-9._%+-])[a-zA-Z0-9._%+-]{1,64}@[\p{L}\p{M}\p{N}.-]+\.[\p{L}]{2,63}"#,
    #"(?<![a-zA-Z0-9._-])(?:[a-zA-Z0-9][a-zA-Z0-9-]{0,62}\.)+[a-zA-Z]{2,63}\b(?:[/?#][^\s<>"“”《》，。！？、]*)?"#,
    #"[@＠][\p{L}\p{M}\p{N}_-]+"#,
    #"[#＃][\p{L}\p{N}\p{M}_][\p{L}\p{N}\p{M}_-]*(?:[ \t]+[\p{L}\p{N}\p{M}_][\p{L}\p{N}\p{M}_-]*)+[#＃](?![\p{L}\p{N}\p{M}_])"#,
    #"[#＃][\p{L}\p{N}\p{M}_][\p{L}\p{N}\p{M}_-]*[#＃]?"#,
    #"\R|\t+| {2,}"#, PetSticker.pattern,
  ].joined(separator: "|"), options: [.anchorsMatchLines])
  private var pieces: [Piece] = []
  private(set) var protected: [String] = []
  var prose: String { pieces.filter(\.translate).map(\.value).joined(separator: " ") }

  init(_ text: String) {
    var start = text.startIndex
    for match in Self.tokens.matches(in: text, range: NSRange(start..., in: text)) {
      guard let span = Range(match.range, in: text) else { continue }
      addProse(text[start..<span.lowerBound])
      let token = String(text[span])
      protected.append(token)
      pieces.append(Piece(value: token, translate: false))
      start = span.upperBound
    }
    addProse(text[start...])
  }

  // Keep a long paragraph within individual request bounds. Split at sentence or word
  // boundaries when possible, otherwise between complete grapheme clusters.
  private mutating func addProse(_ text: Substring) {
    var remaining = text
    while !remaining.isEmpty {
      let window = remaining.prefix(512)
      var cut = window.endIndex
      if cut != remaining.endIndex {
        let tail = window.suffix(256)
        if let boundary = tail.lastIndex(where: { "。！？.!?؟".contains($0) })
          ?? tail.lastIndex(where: { $0.isWhitespace }) {
          cut = window.index(after: boundary)
        }
      }
      addChunk(remaining[..<cut])
      remaining = remaining[cut...]
    }
  }

  private mutating func addChunk(_ text: Substring) {
    guard let first = text.firstIndex(where: { !$0.isWhitespace }),
      let last = text.lastIndex(where: { !$0.isWhitespace })
    else {
      pieces.append(Piece(value: String(text), translate: false))
      return
    }
    let core = text[first...last]
    if first != text.startIndex { pieces.append(Piece(value: String(text[..<first]), translate: false)) }
    pieces.append(
      Piece(
        value: String(core),
        translate: core.unicodeScalars.contains(where: CharacterSet.letters.contains)))
    let suffix = text[text.index(after: last)...]
    if !suffix.isEmpty { pieces.append(Piece(value: String(suffix), translate: false)) }
  }

  typealias Fragment = (id: String, text: String)

  /// Model responses can arrive in any order. Only return a complete, validated replacement.
  func translated(_ submit: ([Fragment]) async throws -> [Fragment]) async throws -> String {
    var output = pieces.map(\.value)
    let indices = pieces.indices.filter { pieces[$0].translate }
    let incomplete = Issue(message: "译文不完整，已保留原文。")
    guard !indices.isEmpty else { throw Issue(message: "没有可翻译的文字。") }
    var pending = indices[...]
    while !pending.isEmpty {
      try Task.checkCancellation()
      let batch = pending.prefix(16)
      let responses = try await submit(batch.map { (String($0), pieces[$0].value) })
      try Task.checkCancellation()
      var expected = Set(batch)
      for response in responses {
        let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let index = Int(response.id), String(index) == response.id,
              expected.remove(index) != nil
        else { throw incomplete }
        output[index] = text
      }
      guard expected.isEmpty else { throw incomplete }
      pending = pending.dropFirst(batch.count)
    }
    return output.joined()
  }
}
struct LocalizedPostContent<Content: View>: View {
  let original: String
  @ViewBuilder let content: (String) -> Content
  @EnvironmentObject private var store: Store
  @Environment(\.locale) private var locale
  private var enabled: Bool { store.languagePreferences.useTranslation }
  private var automatic: Bool { store.languagePreferences.automatic }
  private var excluded: Bool {
    guard let code = source?.languageCode?.identifier else { return false }
    return store.languagePreferences.originalLanguages.contains(code)
  }
  @State private var source: Locale.Language?
  @State private var translated: String?
  @State private var showing = false
  @State private var working = false
  @State private var note = ""
  @State private var systemSheet = false
  @State private var nativeRequest: UUID?
  @State private var repeatRequest = 0
  private var segments: TranslationParts { TranslationParts(original) }
  private var target: Locale.Language {
    Locale.Language(identifier: Locale.preferredLanguages.first ?? locale.identifier)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if #available(iOS 18, *) { content(enabled && showing ? (translated ?? original) : original) }
      else if #available(iOS 17.4, *), enabled {
        content(original).translationPresentation(isPresented:$systemSheet, text:original)
      } else { content(original) }
      if enabled, source != nil {
        HStack(spacing: 8) {
          if working { ProgressView().controlSize(.mini) }
          if showing && translated != nil { Text("Apple 翻译").foregroundStyle(Color.mutedInk) }
          Button {
            if #available(iOS 18, *) {
              if translated != nil { showing.toggle() } else { repeatRequest += 1 }
            } else { systemSheet = true }
          } label: {
            Text(translated == nil ? "翻译" : (showing ? "查看原文" : "查看译文"))
              .fontWeight(.medium).tapTarget()
          }.buttonStyle(.plain).disabled(working).foregroundStyle(Color.accentInk)
          if #available(iOS 18, *), let code = source?.languageCode?.identifier {
            Menu {
              if excluded {
                Button("恢复此语言自动翻译", systemImage: "translate") { store.languagePreferences.originalLanguages.remove(code) }
              } else {
                Button("总是显示此语言的原文", systemImage: "text.alignleft") {
                  showing = false
                  repeatRequest = 0
                  store.languagePreferences.originalLanguages.insert(code)
                }
              }
            } label: {
              Image(systemName: "ellipsis").tapTarget()
            }
            .accessibilityLabel("翻译设置").accessibilityIdentifier("translation-options-" + code)
          }
        }.font(.footnote)
        if repeatRequest > 0 && !note.isEmpty { Text(note).font(.caption).foregroundStyle(Color.mutedInk) }
      }
    }
    .background {
      if #available(iOS 18, *), enabled, let source, let nativeRequest {
        NativeTextTranslation(parts: segments, source: source, target: target) { outcome in
          guard store.languagePreferences.useTranslation, self.nativeRequest == nativeRequest else { return }
          self.nativeRequest = nil
          switch outcome {
          case .success(let value):
            translated = value
            showing = true
            note = ""
            working = false
          case .failure: working = false; showing = false; note = "系统翻译暂不可用，已显示原文。"
          }
        }.id(nativeRequest)
      }
    }
    .task(
      id:
        "\(original)-\(enabled)-\(target.maximalIdentifier)-\(automatic)-\(store.languagePreferences.originalLanguages.sorted())-\(repeatRequest)"
    ) {
      working = false
      note = ""
      nativeRequest = nil
      guard enabled else { source = nil; translated = nil; showing = false; return }
      guard #available(iOS 17.4, *) else { source = nil; return }
      let recognizer = NLLanguageRecognizer()
      recognizer.processString(String(segments.prose.prefix(1400)))
      guard !segments.prose.isEmpty, let raw = recognizer.dominantLanguage else {
        source = nil
        return
      }
      let language = Locale.Language(identifier: raw.rawValue)
      let chineseScriptsDiffer =
        language.languageCode?.identifier == "zh"
        && Locale.Language(identifier: language.maximalIdentifier).script
          != Locale.Language(identifier: target.maximalIdentifier).script
      guard language.languageCode != target.languageCode || chineseScriptsDiffer else {
        source = nil
        return
      }
      source = language
      guard #available(iOS 18, *) else { return }
      guard
        (automatic
          && !store.languagePreferences.originalLanguages.contains(
            language.languageCode?.identifier ?? ""))
          || repeatRequest > 0
      else {
        showing = false
        return
      }
      if translated != nil {
        showing = true
        return
      }
      working = true
      let status = await LanguageAvailability().status(from:language, to:target)
      guard !Task.isCancelled, store.languagePreferences.useTranslation else { return }
      switch status {
      case .installed: nativeRequest = UUID()
      case .supported where repeatRequest > 0: nativeRequest = UUID()
      case .supported: working = false; note = "轻点翻译可下载系统语言包。"
      default: working = false; note = "系统暂不支持这组语言，已显示原文。"
      }
    }
    .onChange(of: original) { _, _ in
      translated = nil
      showing = false
      repeatRequest = 0
    }
    .onChange(of: target) { _, _ in translated = nil; showing = false; repeatRequest = 0 }
    .onChange(of: enabled) { _, active in repeatRequest = 0; if !active { systemSheet = false } }
    .onChange(of: automatic) { _, _ in repeatRequest = 0 }
    .onDisappear {
      nativeRequest = nil
    }
  }

}
@available(iOS 18, *)
struct NativeTextTranslation: View {
  let parts: TranslationParts
  let source, target: Locale.Language
  let done: (Result<String, Error>) -> Void
  var body: some View {
    Color.clear.translationTask(source: source, target: target) { session in
      do {
        try Task.checkCancellation()
        try await session.prepareTranslation()
        let value = try await parts.translated { batch in
          let requests = batch.map { TranslationSession.Request(sourceText: $0.text, clientIdentifier: $0.id) }
          let responses = try await session.translations(from: requests)
          return responses.map { ($0.clientIdentifier ?? "", $0.targetText) }
        }
        if !Task.isCancelled { done(.success(value)) }
      } catch { if !Task.isCancelled { done(.failure(error)) } }
    }.accessibilityHidden(true)
  }
}
