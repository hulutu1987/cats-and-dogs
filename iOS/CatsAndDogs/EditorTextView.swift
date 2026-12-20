import SwiftUI
import UIKit

/// One image is one editable character. Only the corresponding portable token leaves the view.
private final class StickerAttachment: NSTextAttachment {
  var token = ""
}

final class StickerEditor: UITextView {
  private var baseAttributes: [NSAttributedString.Key: Any] {
    [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label]
  }

  var source: String { source(in: NSRange(location: 0, length: textStorage.length)) }
  var sourceSelection: NSRange {
    let start = min(selectedRange.location, textStorage.length)
    let selection = NSRange(location: start, length: min(selectedRange.length, textStorage.length - start))
    return NSRange(location: source(in: NSRange(location: 0, length: start)).utf16.count,
                   length: source(in: selection).utf16.count)
  }

  private func source(in range: NSRange) -> String {
    let value = textStorage.string as NSString
    guard range.length > 0 else { return "" }
    var output = ""
    textStorage.enumerateAttribute(.attachment, in: range) { item, span, _ in
      if let sticker = item as? StickerAttachment {
        output += sticker.token
      } else {
        output += value.substring(with: span)
      }
    }
    return output
  }

  func render(_ value: String, selection: NSRange? = nil, notify: Bool = false) {
    let attributes = baseAttributes
    let result = NSMutableAttributedString(string: value, attributes: attributes)
    var caret = selection ?? NSRange(location: result.length, length: 0)
    let font = UIFont.preferredFont(forTextStyle: .body)
    let side = min(font.lineHeight * 1.48, 54)
    for (span, sticker) in PetSticker.matches(in: value).reversed() {
      guard let image = UIImage(named: sticker.id) else { continue }
      let item = StickerAttachment()
      item.image = image
      item.token = sticker.token
      item.accessibilityLabel = sticker.label
      item.bounds = CGRect(x: 0, y: (font.capHeight - side) / 2, width: side, height: side)
      let attachment = NSMutableAttributedString(attachment: item)
      attachment.addAttributes(attributes, range: NSRange(location: 0, length: 1))
      result.replaceCharacters(in: span, with: attachment)
      func collapsed(_ offset: Int) -> Int {
        offset <= span.location ? offset : max(span.location + 1, offset - span.length + 1)
      }
      let start = collapsed(caret.location)
      caret = NSRange(location: start, length: collapsed(NSMaxRange(caret)) - start)
    }
    attributedText = result
    selectedRange = caret
    typingAttributes = attributes
    accessibilityValue = value.contains("[") ? value : nil
    if notify {
      delegate?.textViewDidChange?(self)
      if isScrollEnabled { scrollRangeToVisible(caret) }
    }
  }

  override func copy(_ sender: Any?) {
    guard selectedRange.length > 0 else { return }
    UIPasteboard.general.string = source(in: selectedRange)
  }

  override func cut(_ sender: Any?) {
    guard isEditable, selectedRange.length > 0 else { return }
    copy(sender)
    if let selectedTextRange { replace(selectedTextRange, withText: "") }
  }
}

enum PostFormat: String, CaseIterable, Identifiable {
  case heading, bold, quote, list
  var id: Self { self }
  var title: String {
    switch self {
    case .heading: "标题"; case .bold: "加粗"; case .quote: "引用"; case .list: "列表"
    }
  }
  var icon: String {
    switch self {
    case .heading: "textformat.size"; case .bold: "bold"
    case .quote: "text.quote"; case .list: "list.bullet"
    }
  }
  fileprivate var prefix: String {
    switch self {
    case .heading: "## "; case .quote: "> "; case .list: "- "; case .bold: "**"
    }
  }

  func apply(to editor: StickerEditor) {
    let text = editor.source as NSString
    let current = editor.sourceSelection
    let cursor = min(current.location, text.length)
    let selection = NSRange(location: cursor, length: min(current.length, text.length - cursor))
    var range = selection, replacement = "", next = selection
    switch self {
    case .bold:
      let marker = prefix
      let selected = text.substring(with: selection)
      let count = marker.utf16.count
      if selection.location >= count, NSMaxRange(selection) + count <= text.length,
         text.substring(with: NSRange(location: selection.location - count, length: count)) == marker,
         text.substring(with: NSRange(location: NSMaxRange(selection), length: count)) == marker {
        range = NSRange(location: selection.location - count, length: selection.length + count * 2)
        replacement = selected; next.location -= count
      } else {
        replacement = marker + selected + marker
        next.location += count
      }
    case .heading, .quote, .list:
      range = text.lineRange(for: selection)
      var source = text.substring(with: range)
      let trailingBreak = source.hasSuffix("\n")
      if trailingBreak { source.removeLast() }
      let lines = source.components(separatedBy: "\n")
      let removing = lines.allSatisfy { $0.hasPrefix(prefix) }
      replacement = lines.map { line in removing ? String(line.dropFirst(prefix.count)) : prefix + line }.joined(separator: "\n")
      if trailingBreak { replacement += "\n" }
      let length = replacement.utf16.count
      if selection.length == 0 {
        let offset = selection.location - range.location + (removing ? -prefix.utf16.count : prefix.utf16.count)
        next = NSRange(location: range.location + min(max(0,offset),length), length: 0)
      } else {
        next = NSRange(location: range.location, length: max(0,length - (trailingBreak ? 1 : 0)))
      }
    }
    if editor.text.contains("\u{FFFC}") {
      let value = text.replacingCharacters(in: range, with: replacement)
      editor.render(value, selection: next, notify: true)
      editor.becomeFirstResponder()
      return
    }
    guard let start = editor.position(from: editor.beginningOfDocument, offset: range.location),
      let end = editor.position(from: start, offset: range.length),
      let selectionRange = editor.textRange(from: start, to: end) else { return }
    editor.replace(selectionRange, withText: replacement)
    editor.selectedRange = next
    editor.becomeFirstResponder()
  }
}

@MainActor final class TextFormatting: ObservableObject {
  static var systemSupported: Bool {
    if #available(iOS 18.2, *) { return UIWritingToolsCoordinator.isWritingToolsAvailable }
    return false
  }
  @Published var interacting = false
  weak var editor: StickerEditor?
  private var insertion: NSRange?
  private var restoreFocus = false
  var picking: Bool { insertion != nil }

  func beginPicking() {
    guard let editor else { return }
    editor.unmarkText()
    restoreFocus = editor.isFirstResponder
    insertion = editor.sourceSelection
    editor.resignFirstResponder()
  }

  func insert(_ sticker: PetSticker, limit: Int) -> Bool {
    guard let editor, let insertion else { return false }
    let text = editor.source as NSString
    guard NSMaxRange(insertion) <= text.length else { return false }
    let value = text.replacingCharacters(in: insertion, with: sticker.token)
    guard value.trimmed.unicodeScalars.count <= limit else { return false }
    let caret = NSRange(location: insertion.location + sticker.token.utf16.count, length: 0)
    editor.render(value, selection: caret, notify: true)
    return true
  }

  func finishPicking() {
    insertion = nil
    if restoreFocus { editor?.becomeFirstResponder() }
    restoreFocus = false
  }

  func showWritingTools() -> Bool {
    guard #available(iOS 18.2, *), Self.systemSupported, let editor,
          editor.writingToolsBehavior != .none, !editor.text.isEmpty else { return false }
    editor.becomeFirstResponder()
    if editor.selectedRange.length == 0 { editor.selectedRange = NSRange(location:0, length:editor.text.utf16.count) }
    let action = #selector(UIResponderStandardEditActions.showWritingTools(_:))
    guard editor.canPerformAction(action, withSender:editor) else { return false }
    return UIApplication.shared.sendAction(action, to:editor, from:editor, for:nil)
  }
  func apply(_ value: PostFormat) { if let editor { value.apply(to: editor) } }
}

struct EditorTextView: UIViewRepresentable {
  @Binding var text: String
  var control: TextFormatting
  var placeholder: String
  var allowWriting: Bool
  var identifier = "compose-text"
  var comment = false
  var fillsSpace = false
  var focus: Binding<Bool>?

  func makeUIView(context: Context) -> StickerEditor {
    let view = StickerEditor()
    view.delegate = context.coordinator
    view.font = .preferredFont(forTextStyle: .body); view.adjustsFontForContentSizeCategory = true
    view.backgroundColor = .clear; view.textColor = .label; view.tintColor = .tintColor
    view.isScrollEnabled = comment || fillsSpace
    view.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
    view.textContainer.lineFragmentPadding = 0
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    view.accessibilityIdentifier = identifier
    view.accessibilityLabel = placeholder
    control.editor = view
    return view
  }
  func updateUIView(_ view: StickerEditor, context: Context) {
    context.coordinator.parent = self
    if #available(iOS 18, *), view.isWritingToolsActive { return }
    if view.markedTextRange == nil, view.source != text { view.render(text) }
    view.accessibilityLabel = placeholder; control.editor = view
    if #available(iOS 18.0, *) {
      let behavior: UIWritingToolsBehavior = allowWriting ? .complete : .none
      if view.writingToolsBehavior != behavior { view.writingToolsBehavior = behavior }
      view.allowedWritingToolsResultOptions = .plainText
    }
    if let focus, focus.wrappedValue != view.isFirstResponder, !control.picking {
      DispatchQueue.main.async { [weak view] in
        guard let view, view.window != nil, !control.picking else { return }
        if focus.wrappedValue { view.becomeFirstResponder() }
        else { view.resignFirstResponder() }
      }
    }
  }
  func sizeThatFits(_ proposal: ProposedViewSize, uiView: StickerEditor, context: Context) -> CGSize? {
    guard let width = proposal.width, width > 0, width.isFinite else { return nil }
    if fillsSpace { return CGSize(width: width, height: max(80, proposal.height ?? 112)) }
    let size = uiView.sizeThatFits(.init(width: width, height: .greatestFiniteMagnitude))
    if comment {
      let maxHeight = UIFont.preferredFont(forTextStyle: .body).lineHeight * 4 + 16
      return CGSize(width: width, height: min(maxHeight, max(44, size.height)))
    }
    return CGSize(width: width, height: max(112, size.height))
  }
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  final class Coordinator: NSObject, UITextViewDelegate {
    var parent: EditorTextView
    init(_ parent: EditorTextView) { self.parent = parent }
    func textViewDidChange(_ view: UITextView) {
      guard let editor = view as? StickerEditor, !parent.control.interacting else { return }
      let value = editor.source
      if editor.markedTextRange == nil, !PetSticker.matches(in: editor.text).isEmpty {
        editor.render(value, selection: editor.sourceSelection)
      }
      editor.accessibilityValue = value.contains("[") ? value : nil
      if parent.text != value { parent.text = value }
    }
    func textViewDidBeginEditing(_ view: UITextView) {
      if parent.focus?.wrappedValue == false { parent.focus?.wrappedValue = true }
    }
    func textViewDidEndEditing(_ view: UITextView) {
      textViewDidChange(view)
      if parent.focus?.wrappedValue == true { parent.focus?.wrappedValue = false }
    }
    @available(iOS 18, *)
    func textView(_ textView: UITextView, writingToolsIgnoredRangesInEnclosingRange enclosingRange: NSRange) -> [NSValue] {
      // UIKit expects ranges relative to the substring passed to Writing Tools.
      var protected: [NSValue] = []
      textView.textStorage.enumerateAttribute(.attachment, in: enclosingRange) { attachment, range, _ in
        guard attachment is StickerAttachment else { return }
        protected.append(NSValue(range: NSRange(location: range.location - enclosingRange.location, length: range.length)))
      }
      return protected
    }
    @available(iOS 18, *) func textViewWritingToolsWillBegin(_ textView: UITextView) { parent.control.interacting = true }
    @available(iOS 18, *) func textViewWritingToolsDidEnd(_ textView: UITextView) {
      parent.control.interacting = false
      textViewDidChange(textView)
    }
  }
}
