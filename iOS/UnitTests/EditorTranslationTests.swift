import XCTest
@testable import CatsAndDogs

final class EditorTranslationTests: XCTestCase {
  func testLegacyPreferencesAndIndependentTarget() throws {
    let legacy = Data(#"{"automatic":false,"originalLanguages":["fr"]}"#.utf8)
    var prefs = try JSONDecoder().decode(LanguagePreferences.self, from: legacy)
    XCTAssertEqual(prefs.editorTarget, "en")
    prefs.editorTarget = "ar"
    let current = try JSONDecoder().decode(LanguagePreferences.self, from: JSONEncoder().encode(prefs))
    XCTAssertEqual(current.editorTarget, "ar")
    XCTAssertFalse(current.automatic)
    XCTAssertEqual(current.originalLanguages, ["fr"])
    XCTAssertTrue(current.useTranslation)
    prefs.translation = false
    XCTAssertFalse(prefs.useTranslation)
    prefs.translation = true
    prefs.enabled = false
    XCTAssertFalse(prefs.useTranslation)
  }

  func testTargetSearchAndDetection() throws {
    let supported = ["ar-AE","en-US","en-GB","zh-TW","zh-CN","fr"].map { Locale.Language(identifier: $0) }
    XCTAssertEqual(EditorLanguage.options(supported, matching: ""), ["en","zh-Hans","zh-Hant","ar","fr"])
    for query in ["arabic","阿拉伯","العربية"] {
      XCTAssertEqual(EditorLanguage.options(supported, matching: query), ["ar"])
    }
    XCTAssertEqual(EditorLanguage.options(supported, matching: "中文").count, 2)
    var draft = EditorDraft()
    draft.text = "#旅行# **The sun is shining today. Let us walk along the beach together.**"
    XCTAssertEqual(try EditorTranslationRequest(draft, target: "fr").detectSource().languageCode?.identifier, "en")
    XCTAssertThrowsError(try EditorTranslationRequest(draft, target: "en").detectSource())
    draft.text = "https://example.com #旅行#"
    XCTAssertThrowsError(try EditorTranslationRequest(draft, target: "en").detectSource())
  }

  @MainActor func testSwitchTargetReloadAndRestoreOriginal() throws {
    let library = EditorDraftLibrary()
    let user = UUID().uuidString
    library.bind(namespace: "translation-test", user: user)
    defer { library.unbind(erase: true) }
    let id = library.create(kind: "long")
    let original = "## Morning\n#coast **Hello!**"
    library.update(id) { $0.text = original; $0.layout = "wide"; $0.visibility = "private" }
    let a = EditorTranslationRequest(try XCTUnwrap(library.current(id)), target: "fr")
    library.setCity(PostCityChoice(city: "Lisbon", mode: .automatic), for: id)
    try library.applyTranslation("## Matin\n#coast **Bonjour !**", for: a)
    let b = EditorTranslationRequest(try XCTUnwrap(library.current(id)), target: "zh-Hans")
    XCTAssertEqual(b.source, original)
    let value = "## 清晨\n#coast **你好！**"
    try library.applyTranslation(value, for: b)
    library.close(id)
    library.unbind(erase: false)
    library.bind(namespace: "translation-test", user: user)
    let restored = try XCTUnwrap(library.current(id))
    XCTAssertEqual(restored.text, value)
    XCTAssertEqual(restored.translationSource, original)
    XCTAssertEqual(restored.visibility, "private")
    XCTAssertEqual(restored.layout, "wide")
    XCTAssertEqual(restored.locationCity, "Lisbon")
    library.restoreTranslationSource(id)
    XCTAssertEqual(library.current(id)?.text, original)
    XCTAssertNil(library.current(id)?.translationSource)
  }

  @MainActor func testNoReplacementAfterTypingCancellationOrSubmission() throws {
    let library = EditorDraftLibrary()
    library.bind(namespace: "translation-test", user: UUID().uuidString)
    defer { library.unbind(erase: true) }
    let id = library.create()
    library.update(id) { $0.text = "First version" }
    let old = EditorTranslationRequest(try XCTUnwrap(library.current(id)), target: "fr")
    for text in [" \n", String(repeating: "文", count: 3001)] {
      XCTAssertThrowsError(try library.applyTranslation(text, for: old))
      XCTAssertEqual(library.current(id)?.text, "First version")
      XCTAssertNil(library.current(id)?.translationSource)
    }
    try library.applyTranslation("Première version", for: old)
    library.update(id) { $0.text += "!" }
    XCTAssertNil(library.current(id)?.translationSource)
    library.restoreTranslationSource(id)
    XCTAssertThrowsError(try library.applyTranslation("stale", for: old))
    XCTAssertEqual(library.current(id)?.text, "Première version!")
    let current = EditorTranslationRequest(try XCTUnwrap(library.current(id)), target: "ar")
    let revision = library.current(id)?.requestID
    XCTAssertTrue(library.markAttempt(id, pending: true))
    XCTAssertThrowsError(try library.applyTranslation("stale", for: current))
    XCTAssertEqual(library.current(id)?.text, "Première version!")
    XCTAssertEqual(library.current(id)?.requestID, revision)
  }
}
