import SwiftUI
import UIKit

/// The wire format stays plain text in drafts, Firestore and the full community service.
struct PetSticker: Identifiable, Equatable {
  enum Animal: String, CaseIterable, Identifiable {
    case cat, dog
    var id: Self { self }
    var label: String { self == .cat ? "猫猫" : "狗狗" }
  }
  static let moods = ["开心", "大笑", "比心", "害羞", "得意", "委屈", "生气", "震惊", "疑问", "困了", "加油", "再见"]
  let animal: Animal
  let index: Int
  var mood: String { Self.moods[index] }
  var label: String { animal.label + mood }
  var token: String { "[" + label + "]" }
  var id: String { "sticker_" + animal.rawValue + "_" + String(format: "%02d", index + 1) }

  static let all = Animal.allCases.flatMap { animal in moods.indices.map { PetSticker(animal: animal, index: $0) } }
  static let tokens = Dictionary(uniqueKeysWithValues: all.map { ($0.token, $0) })
  static let pattern = "(?:" + all.map { NSRegularExpression.escapedPattern(for: $0.token) }.joined(separator: "|") + ")"
  private static let regex = try! NSRegularExpression(pattern: pattern)

  static func matches(in text: String) -> [(range: NSRange, sticker: Self)] {
    guard text.contains("[") else { return [] }
    let value = text as NSString
    return regex.matches(in: text, range: NSRange(location: 0, length: value.length)).compactMap { match in
      tokens[value.substring(with: match.range)].map { (match.range, $0) }
    }
  }

  /// An excerpt should never leave the first half of a known token exposed to readers.
  static func excerpt(_ text: String, limit: Int) -> String {
    guard let end = text.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex), end != text.endIndex else { return text }
    let prefix = text[..<end]
    if let start = prefix.lastIndex(of: "["), text.distance(from: start, to: end) < 6,
       tokens[String(text[start...].prefix(6))] != nil { return String(prefix[..<start]) }
    return String(prefix)
  }
}

/// Uses SwiftUI text runs so wrapped lines, headings and bold ranges remain selectable.
struct StickerText: View {
  private let content: AttributedString
  private let compact: Bool
  @ScaledMetric(relativeTo: .body) private var side: CGFloat = 29

  init(_ string: String, compact: Bool = false) {
    content = AttributedString(string)
    self.compact = compact
  }

  init(_ content: AttributedString, compact: Bool = false) {
    self.content = content
    self.compact = compact
  }

  var body: some View {
    if content.runs.contains(where: { $0.link != nil }) { label.opensInlineLinks() }
    else { label }
  }

  @ViewBuilder private var label: some View {
    let original = String(content.characters)
    let matches = PetSticker.matches(in: original)
    if matches.isEmpty {
      Text(content)
    } else {
      let standalone = !compact && matches.count <= 3 && matches.reduce(0) { $0 + $1.range.length } == original.utf16.count
      let width: CGFloat = standalone ? [104.0, 80.0, 62.0][matches.count - 1] : min(side * (compact ? 0.82 : 1), 48)
      // The selectable UIKit text backing a SwiftUI Text omits image runs from VoiceOver.
      // Keep its selection gestures, and expose the complete readable text on the container.
      VStack(alignment: .leading, spacing: 0) {
        rendered(matches, size: width, standalone: standalone)
      }
      .accessibilityElement(children: .ignore)
      .accessibilityAddTraits(.isStaticText)
      .accessibilityLabel(Text(verbatim: original))
      .accessibilityIdentifier("sticker-content")
      .accessibilityAction(named: "复制带表情的文字") { UIPasteboard.general.string = original }
    }
  }

  private func rendered(_ matches: [(range: NSRange, sticker: PetSticker)],
                        size: CGFloat, standalone: Bool) -> Text {
    var runs: [Text] = []
    var cursor = content.startIndex
    for (range, sticker) in matches {
      guard let span = Range(range, in: content), let image = UIImage(named: sticker.id)?.cgImage else { continue }
      if cursor < span.lowerBound { runs.append(Text(AttributedString(content[cursor..<span.lowerBound]))) }
      let resized = UIImage(cgImage: image, scale: CGFloat(image.width) / size, orientation: .up)
      let artwork = Image(uiImage: resized).renderingMode(.original)
      runs.append(Text(artwork).baselineOffset(standalone ? 0 : -size * 0.24))
      cursor = span.upperBound
    }
    if cursor < content.endIndex { runs.append(Text(AttributedString(content[cursor...]))) }
    // Balance the interpolation tree for articles containing many stickers.
    func joined(_ chunk: ArraySlice<Text>) -> Text {
      if chunk.count <= 1 { return chunk.first ?? Text("") }
      let mid = chunk.startIndex + chunk.count / 2
      return Text("\(joined(chunk[..<mid]))\(joined(chunk[mid...]))")
    }
    return joined(runs[...])
  }
}

struct StickerButton: View {
  let control: TextFormatting
  let limit: Int
  var comment = false
  @State private var showing = false
  @State private var issue = ""

  var body: some View {
    Group {
      if comment { trigger.buttonStyle(CommentActionStyle()) } else { trigger }
    }
    .accessibilityLabel("猫狗表情")
    .accessibilityHint("选择表情，插入到当前光标位置")
    .accessibilityIdentifier(comment ? "comment-stickers" : "post-stickers")
    .sheet(isPresented: $showing, onDismiss: { control.finishPicking() }) {
      StickerPicker { sticker in
        if control.insert(sticker, limit: limit) { showing = false }
        else { issue = "插入后将超过 \(limit) 字限制，请先缩短文字。" }
      }
      .alert("无法插入表情", isPresented: Binding(get: { !issue.isEmpty }, set: { if !$0 { issue = "" } })) {
        Button("好", role: .cancel) {}
      } message: { Text(issue) }
    }
  }

  private var trigger: some View {
    Button {
      control.beginPicking()
      showing = true
    } label: {
      if comment {
        Image(systemName: "face.smiling")
      } else {
        Image(systemName: "face.smiling").font(.title3.weight(.medium))
          .dynamicTypeSize(...DynamicTypeSize.xxxLarge).tapTarget()
      }
    }
  }
}

private struct StickerPicker: View {
  let select: (PetSticker) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var type
  @State private var animal = PetSticker.Animal.cat
  @ScaledMetric(relativeTo: .body) private var width: CGFloat = 65

  var body: some View {
    NavigationStack {
      VStack(spacing: 6) {
        HStack(spacing: 6) {
          ForEach(PetSticker.Animal.allCases) { option in
            let active = animal == option
            let pet: PetKind = option == .cat ? .cat : .dog
            Button {
              animal = option
            } label: {
              HStack(spacing: 8) {
                Image(PetSticker(animal: option, index: 0).id)
                  .resizable().scaledToFit().frame(width: 31, height: 31)
                Text(option.label).font(.subheadline.weight(active ? .bold : .medium))
              }
              .frame(maxWidth: .infinity, minHeight: 46)
              .foregroundStyle(active ? pet.ink : Color.mutedInk)
              .background(active ? pet.wash : .clear, in: Capsule())
              .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(option.label)
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier("stickers-" + option.rawValue)
          }
        }
        .padding(4).background(Color.softSurface, in: Capsule())
        .padding(.horizontal, 20).padding(.top, 6)
        .sensoryFeedback(.selection, trigger: animal)
        ScrollView {
          let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: type.isAccessibilitySize ? 2 : (type >= .xxLarge ? 3 : 4))
          LazyVGrid(columns: columns, spacing: 13) {
            ForEach(PetSticker.all.filter { $0.animal == animal }) { item in
              Button {
                select(item)
              } label: {
                VStack(spacing: 4) {
                  Image(item.id).resizable().scaledToFit()
                    .frame(maxWidth: min(width, 86), maxHeight: min(width, 86))
                    .aspectRatio(1, contentMode: .fit)
                  Text(item.mood).font(.caption.weight(.medium)).foregroundStyle(Color.mutedInk)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .accessibilityLabel(item.label)
              .accessibilityIdentifier(item.id)
            }
          }
          .padding(.horizontal, 16).padding(.vertical, 12)
        }.id(animal)
      }
      .frame(maxWidth: 540)
      .navigationTitle("猫狗表情").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button { dismiss() } label: { Image(systemName: "xmark") }
            .accessibilityLabel("关闭").accessibilityIdentifier("close-stickers")
        }
      }
    }
    .presentationDetents(type >= .xxLarge ? [.large] : [.height(440), .large])
    .presentationDragIndicator(.visible)
  }
}
