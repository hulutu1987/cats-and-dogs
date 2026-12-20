import NaturalLanguage
import SwiftUI
import Translation

/// Compare the editable text, not the submission ID. Location can finish resolving during translation.
struct EditorTranslationRequest: Identifiable {
  let id = UUID()
  let draftID, input, source, target: String
  let parts: TranslationParts

  init(_ draft: EditorDraft, target: String) {
    draftID = draft.id
    input = draft.text
    source = draft.translationSource ?? draft.text
    self.target = target
    parts = TranslationParts(source)
  }

  func detectSource() throws -> Locale.Language {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(String(parts.prose.prefix(1800)))
    guard let raw = recognizer.dominantLanguage, raw != .undetermined else {
      throw Issue(message: "没能识别原文语言，请多写几个字再试。")
    }
    let language = Locale.Language(identifier: raw.rawValue)
    if EditorLanguage.key(language) == target {
      throw Issue(message: "原文已是\(EditorLanguage.title(target))，请选择其他语言。")
    }
    return language
  }
}

extension EditorDraftLibrary {
  func applyTranslation(_ text: String, for request: EditorTranslationRequest) throws {
    guard let draft = current(request.draftID), draft.text == request.input,
          (draft.translationSource ?? draft.text) == request.source,
          !draft.submitted else { throw CancellationError() }
    guard !text.trimmed.isEmpty else { throw Issue(message: "没有收到译文，请重试。") }
    guard text.trimmed.unicodeScalars.count <= draft.textLimit else {
      throw Issue(message: "译文超过 \(draft.textLimit) 字，已保留当前内容。")
    }
    guard draft.text != text, request.source != text else { return }
    update(draft.id) {
      $0.text = text
      $0.translationSource = request.source
    }
  }

  func restoreTranslationSource(_ id: String) {
    guard let draft = current(id), let original = draft.translationSource else { return }
    update(id) { $0.text = original; $0.translationSource = nil }
  }
}

enum EditorLanguage {
  static let common = ["en", "zh-Hans", "zh-Hant", "ar", "ja", "ko", "fr", "es", "de", "it", "pt", "ru", "tr", "th", "vi"]
  static func key(_ language: Locale.Language) -> String {
    guard let code = language.languageCode?.identifier else { return language.minimalIdentifier }
    if code == "zh" {
      return Locale.Language(identifier: language.maximalIdentifier).script?.identifier == "Hant"
        ? "zh-Hant" : "zh-Hans"
    }
    return code
  }
  static func title(_ key: String, in locale: Locale = Locale(identifier: "zh-Hans")) -> String {
    locale.localizedString(forIdentifier: key) ?? key
  }
  static func options(_ supported: [Locale.Language], matching query: String) -> [String] {
    // Keep the picker usable if the system catalog is temporarily unavailable. Check each pair before translating.
    let codes = supported.isEmpty ? Set(common) : Set(supported.map(key))
    let rest = codes.subtracting(common).sorted { title($0).localizedStandardCompare(title($1)) == .orderedAscending }
    let ordered = common.filter(codes.contains) + rest
    let needle = query.trimmed
    return ordered.filter { code in
      needle.isEmpty || [code, title(code), title(code, in: Locale(identifier: code)),
                         title(code, in: Locale(identifier: "en"))]
        .contains { $0.localizedCaseInsensitiveContains(needle) }
    }
  }
}

@available(iOS 18, *)
private struct EditorLanguagePicker: View {
  @Environment(\.interestPalette) private var palette
  let selected: String
  let choose: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var search = ""
  @State private var supported: [Locale.Language]?
  var body: some View {
    NavigationStack {
      Group {
        if let supported {
          let choices = EditorLanguage.options(supported, matching: search)
          List(choices, id: \.self) { code in
            Button {
              choose(code)
              dismiss()
            } label: {
              HStack {
                let title = EditorLanguage.title(code)
                let local = EditorLanguage.title(code, in: Locale(identifier: code))
                VStack(alignment: .leading, spacing: 3) {
                  Text(title).foregroundStyle(Color.ink)
                  if local != title { Text(local).font(.subheadline).foregroundStyle(.secondary) }
                }
                Spacer()
                if code == selected { Image(systemName: "checkmark").foregroundStyle(palette.ink) }
              }.frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityAddTraits(code == selected ? .isSelected : [])
            .accessibilityIdentifier("translation-target-" + code)
          }.overlay {
            if choices.isEmpty { ContentUnavailableView.search(text: search) }
          }
        } else { ProgressView() }
      }
      .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索语言")
      .navigationTitle("目标语言").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
      .task { supported = await LanguageAvailability().supportedLanguages }
    }
  }
}

@available(iOS 17.4, *)
struct EditorTranslationBar: View {
  let draft: EditorDraft
  @ObservedObject var formatting: TextFormatting
  @Binding var request: EditorTranslationRequest?
  @EnvironmentObject private var store: Store
  @EnvironmentObject private var library: EditorDraftLibrary
  @Environment(\.dynamicTypeSize) private var size
  @State private var picking = false
  @State private var pendingTarget: String?
  @State private var ready: (job: EditorTranslationRequest, language: Locale.Language)?
  @State private var legacy: EditorTranslationRequest?
  @State private var showLegacy = false
  @State private var note = ""
  private var enabled: Bool { store.languagePreferences.useTranslation }
  private var target: String { store.languagePreferences.editorTarget }
  private var empty: Bool { draft.text.trimmed.isEmpty }
  private var layout: AnyLayout {
    size >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 10))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      layout {
        if enabled {
          if #available(iOS 18, *) {
            controls
          } else {
            legacyControls
          }
        }
        if draft.translationSource != nil, request == nil {
          Button {
            finishTyping()
            library.restoreTranslationSource(draft.id)
          } label: {
            Label("恢复原文", systemImage: "arrow.uturn.backward").frame(minHeight: 44)
          }.accessibilityIdentifier("editor-translation-restore")
        }
      }.font(.subheadline.weight(.medium))
      if !note.isEmpty {
        Text(note).font(.footnote).foregroundStyle(.secondary)
          .accessibilityIdentifier("editor-translation-notice")
      }
    }
    .background {
      if #available(iOS 18, *), let ready, request?.id == ready.job.id {
        NativeTextTranslation(parts: ready.job.parts, source: ready.language,
                              target: Locale.Language(identifier: ready.job.target)) { result in
          guard request?.id == ready.job.id else { return }
          cancel()
          guard store.languagePreferences.useTranslation else { return }
          switch result {
          case .success(let value): apply(value, ready.job)
          case .failure: note = "翻译未完成，请检查系统语言包后重试。"
          }
        }.id(ready.job.id)
      }
    }
    .task(id: request?.id) {
      if #available(iOS 18, *), let job = request { await prepare(job) }
    }
    .onChange(of: draft.text) { _, text in
      if request?.input != text { cancel() }
      note = ""
    }
    .onChange(of: enabled) { _, active in if !active { cancel(); showLegacy = false } }
    .onDisappear { cancel() }
  }

  @available(iOS 18, *)
  @ViewBuilder private var controls: some View {
    if request != nil {
      HStack {
        ProgressView().controlSize(.small)
        Text("正在翻译为\(EditorLanguage.title(target))…").foregroundStyle(.secondary)
        Button("取消") { cancel() }.frame(minHeight: 44)
          .accessibilityIdentifier("editor-translation-cancel")
      }
    } else {
      Button { start(target) } label: {
        Label("一键翻译", systemImage: "translate").frame(minHeight: 32)
      }.buttonStyle(.bordered).buttonBorderShape(.capsule)
        .disabled(empty).accessibilityIdentifier("editor-translate")
        .accessibilityHint("将全文翻译为\(EditorLanguage.title(target))")
      Button {
        finishTyping()
        picking = true
      } label: {
        HStack(spacing: 5) {
          Text(EditorLanguage.title(target))
          Image(systemName: "chevron.down").font(.caption.bold())
        }.frame(minHeight: 44)
      }.accessibilityLabel("目标语言").accessibilityValue(EditorLanguage.title(target))
        .accessibilityHint("选择后立即翻译全文")
        .accessibilityIdentifier("editor-translation-target")
        .sheet(isPresented: $picking, onDismiss: { applyChoice() }) {
          EditorLanguagePicker(selected: target, choose: { code in pendingTarget = code })
        }
    }
  }

  private var legacyControls: some View {
    Button {
      finishTyping()
      guard let current = library.current(draft.id), !current.submitted else { return }
      legacy = EditorTranslationRequest(current, target: target)
      showLegacy = true
    } label: {
      Label("翻译并选择语言", systemImage: "globe").frame(minHeight: 44)
    }.disabled(empty).accessibilityIdentifier("editor-translate")
      .translationPresentation(isPresented: $showLegacy, text: legacy?.source ?? draft.text) { value in
        guard enabled, let job = legacy else { return }
        guard TranslationParts(value).protected == job.parts.protected else {
          note = "系统译文改变了格式或标记，已保留当前内容。"
          return
        }
        apply(value, job)
      }
  }

  private func finishTyping() {
    formatting.editor?.unmarkText()
    formatting.editor?.resignFirstResponder()
    note = ""
  }

  private func applyChoice() {
    guard let code = pendingTarget, enabled else { return }
    pendingTarget = nil
    store.languagePreferences.editorTarget = code
    start(code)
  }

  private func start(_ code: String) {
    finishTyping()
    guard enabled, !formatting.interacting, let current = library.current(draft.id),
          !current.submitted, !current.text.trimmed.isEmpty else { return }
    request = EditorTranslationRequest(current, target: code)
  }

  @available(iOS 18, *)
  private func prepare(_ job: EditorTranslationRequest) async {
    do {
      let source = try job.detectSource()
      let status = await LanguageAvailability().status(from: source, to: Locale.Language(identifier: job.target))
      guard !Task.isCancelled, request?.id == job.id else { return }
      guard status == .installed || status == .supported else {
        throw Issue(message: "Apple 翻译暂不支持这组语言，请换一种语言。")
      }
      ready = (job, source)
    } catch {
      guard request?.id == job.id else { return }
      cancel()
      note = error.localizedDescription
    }
  }

  private func apply(_ text: String, _ job: EditorTranslationRequest) {
    guard !formatting.interacting, formatting.editor?.markedTextRange == nil else { return }
    if text == job.input || text == job.source { note = "没有需要替换的内容。"; return }
    do { try library.applyTranslation(text, for: job) }
    catch is CancellationError { return }
    catch { note = error.localizedDescription }
  }

  private func cancel() {
    request = nil
    ready = nil
  }
}
