import SwiftUI

let appDisplayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "cats&dogs"

extension Color {
  static let ink = adaptive(0x111827, 0xEEF2F6)
  static let mutedInk = adaptive(0x526170, 0xA6B2BF, highLight: 0x394756, highDark: 0xCCD4DC)
  static let accentInk = adaptive(0x6945BB, 0xC3ACFF, highLight: 0x503293, highDark: 0xE1D7FF)
  // System prominent controls draw a white label, including in dark mode.
  static let actionFill = adaptive(0x6945BB, 0x6544B1, highLight: 0x503293, highDark: 0x503293)
  static let onAccent = adaptive(0xFFFFFF, 0x0B192D)
  static let timelineSurface = adaptive(0xFFFFFF, 0x101317)
  static let softSurface = adaptive(0xF2F5F8, 0x1B2229)
  static let timelineLine = adaptive(0xDDE3E9, 0x303942, highLight: 0xA1ABB6, highDark: 0x66727E)
  static let accentWash = adaptive(0xF1EBFF, 0x30264B)
  static let coral = adaptive(0xBC560F, 0xFFB66C)

  static let sea = ink
  static let fern = accentInk
  static let paper = timelineSurface
  static let mintPaper = accentWash

  static func adaptive(
    _ light: UInt32, _ dark: UInt32, highLight: UInt32? = nil, highDark: UInt32? = nil
  ) -> Color {
    Color(
      uiColor: UIColor { traits in
        let high = traits.accessibilityContrast == .high
        let hex =
          traits.userInterfaceStyle == .dark
          ? (high ? highDark ?? dark : dark) : (high ? highLight ?? light : light)
        return UIColor(
          red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
          blue: CGFloat(hex & 255) / 255, alpha: 1)
      })
  }
}

struct Avatar: View {
  let name: String
  var avatar: String?
  var size: CGFloat = 40
  @ScaledMetric(relativeTo: .body) private var scale = 1.0
  private let colors: [(Color, Color)] = [
    (.adaptive(0xDCEAFF, 0x233D5D), .adaptive(0x245893, 0xBBDBFF)),
    (.adaptive(0xF8DFCE, 0x483023), .adaptive(0x834825, 0xFFCEAA)),
    (.adaptive(0xD9EBE1, 0x243C33), .adaptive(0x29624B, 0xAFDFC7)),
    (.adaptive(0xECE3F6, 0x3A3046), .adaptive(0x675082, 0xE3CAFE)),
    (.adaptive(0xF7E5B9, 0x483B20), .adaptive(0x70551F, 0xF2D79F)),
  ]
  var body: some View {
    let index = name.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) % colors.count }
    let palette = colors[index]
    let side = size * min(scale, 1.35)
    Group {
      if let avatar, AvatarImages.isPreset(avatar) {
        Image("avatar_" + avatar).resizable().scaledToFill()
      } else if let avatar, let image = AvatarImages.photo(avatar) {
        Image(uiImage: image).resizable().scaledToFill()
      } else if name.isEmpty {
        Image(systemName: "person.fill").font(.system(size: side * 0.44)).foregroundStyle(palette.1)
      } else {
        Text(String(name.first ?? "·"))
          .font(.system(size: side * 0.43, weight: .semibold, design: .rounded))
          .foregroundStyle(palette.1)
      }
    }
    .frame(width: side, height: side)
    .background(palette.0)
    .clipShape(RoundedRectangle(cornerRadius: side * 0.18, style: .continuous))
    .accessibilityHidden(true)
  }
}

struct Hairline: View {
  @Environment(\.displayScale) private var displayScale
  var body: some View {
    Rectangle().fill(Color.timelineLine).frame(height: 1 / max(displayScale, 1))
      .accessibilityHidden(true)
  }
}

func petWordmark(_ name: String) -> AttributedString {
  var title = AttributedString(name)
  guard name.hasPrefix("cats&dogs"), let cat = title.range(of: "cats"), let dog = title.range(of: "dogs")
  else { return title }
  title[cat].foregroundColor = PetKind.cat.ink
  title[dog].foregroundColor = PetKind.dog.ink
  return title
}

struct Wordmark: View {
  var body: some View {
    Text(petWordmark("cats&dogs"))
    .font(.system(.title, design: .rounded, weight: .heavy))
    .foregroundStyle(Color.ink).tracking(-1.1).lineLimit(1)
    .fixedSize(horizontal: true, vertical: true)
    .accessibilityElement(children: .ignore).accessibilityLabel("cats&dogs")
    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("timeline-brand")
  }
}

// Elevated controls use the system material. Content buttons and list rows keep their native styles.
extension View {
  func actionCapsule(prominent: Bool) -> some View {
    modifier(AdaptiveActionStyle(prominent: prominent))
      .buttonBorderShape(.capsule)
      .controlSize(.large)
  }

  func actionCircle(prominent: Bool = false, diameter: CGFloat = 44) -> some View {
    let side = max(44, diameter)
    return modifier(AdaptiveActionStyle(prominent: prominent))
      .modifier(CircularActionSize(side: side))
      .buttonBorderShape(.circle)
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
      .frame(width: side, height: side)
      .contentShape(.interaction, Circle())
  }

  func tapTarget() -> some View {
    frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
  }
}

private struct CircularActionSize: ViewModifier {
  let side: CGFloat

  @ViewBuilder func body(content: Content) -> some View {
    if #available(iOS 26, *) {
      content.buttonSizing(.flexible).controlSize(side > 44 ? .large : .regular)
    } else {
      content.controlSize(side > 48 ? .extraLarge : .large)
    }
  }
}

private struct AdaptiveActionStyle: ViewModifier {
  @Environment(\.interestPalette) private var palette
  let prominent: Bool
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  @ViewBuilder func body(content: Content) -> some View {
    if #available(iOS 26, *), !reduceTransparency {
      if prominent { content.buttonStyle(.glassProminent).tint(palette.fill).foregroundStyle(palette.onFill) }
      else { content.buttonStyle(.glass) }
    } else if prominent {
      content.buttonStyle(.borderedProminent).tint(palette.fill).foregroundStyle(palette.onFill)
    } else {
      content.buttonStyle(.bordered)
    }
  }
}

/// Keep the 44 pt hit area outside the glass so it never enlarges the visible circle.
struct CommentActionStyle: ButtonStyle {
  @Environment(\.interestPalette) private var palette
  var prominent = false
  var recording = false
  @Environment(\.isEnabled) private var enabled
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  func makeBody(configuration: Configuration) -> some View {
    let face = configuration.label
      .font(.body.weight(.semibold))
      .dynamicTypeSize(...DynamicTypeSize.xLarge)
      .foregroundStyle(prominent ? palette.onFill : (recording ? Color.coral : palette.ink))
      .frame(width: 36, height: 36)
    return Group {
      if #available(iOS 26, *), !reduceTransparency {
        face.glassEffect(prominent ? .regular.tint(palette.fill) : .regular, in: Circle())
      } else {
        face.background(prominent ? palette.fill : Color.softSurface, in: Circle())
      }
    }
    .opacity(!enabled ? 0.45 : (configuration.isPressed ? 0.65 : 1))
    .frame(width: 44, height: 44)
    .contentShape(Rectangle())
  }
}

struct FloatingCompose: View {
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: "square.and.pencil").font(.title2.weight(.semibold))
    }
    .actionCircle(prominent: true, diameter: 54)
    .accessibilityLabel("发帖").accessibilityIdentifier("new-post")
  }
}

struct TimelineBrand: ToolbarContent {
  @ToolbarContentBuilder var body: some ToolbarContent {
    if #available(iOS 26, *) {
      ToolbarItem(placement: .topBarLeading) { Wordmark().dynamicTypeSize(...DynamicTypeSize.xLarge) }
        .sharedBackgroundVisibility(.hidden)
    } else {
      ToolbarItem(placement: .topBarLeading) { Wordmark().dynamicTypeSize(...DynamicTypeSize.xLarge) }
    }
  }
}
