import CryptoKit
import SwiftUI

/// The server assigns the camp. Percentages affect colour intensity only.
struct InterestPalette: Equatable {
  enum Tone: String {
    case cat, dog, balanced, brand
    var iconName: String? {
      switch self {
      case .cat: "AppIconCat"
      case .dog: "AppIconDog"
      case .balanced, .brand: nil
      }
    }
    var preview: String {
      switch self {
      case .cat: "AffinityIconCat"
      case .dog: "AffinityIconDog"
      case .balanced, .brand: "AffinityIconBalanced"
      }
    }
  }

  let tone: Tone
  let cat: Int
  init(_ affinity: PetAffinity?) {
    guard let affinity, affinity.valid else { tone = .brand; cat = 50; return }
    switch affinity.camp {
    case "cat": tone = .cat
    case "dog": tone = .dog
    default: tone = .balanced
    }
    cat = affinity.cat
  }

  private func ramp(_ start: UInt32, _ end: UInt32) -> UInt32 {
    let amount = tone == .balanced ? cat : abs(cat - 50) * 2
    var rgb: UInt32 = 0
    for shift in [0, 8, 16] {
      let a = Int((start >> shift) & 255), b = Int((end >> shift) & 255)
      rgb |= UInt32((a * (100 - amount) + b * amount + 50) / 100) << shift
    }
    return rgb
  }
  // Bright yellow uses dark text, including in Dark Mode.
  var fillRGB: UInt32 {
    switch tone {
    case .cat: ramp(0x7860A7, 0x6028BF)
    case .dog: ramp(0xFFEB77, 0xFFDC18)
    case .balanced: ramp(0x536077, 0x66587C)
    case .brand: 0x6945BB
    }
  }
  var onFillRGB: UInt32 { tone == .dog ? 0x241D05 : 0xFFFFFF }
  var onFill: Color { .adaptive(onFillRGB, onFillRGB) }
  var fill: Color {
    if tone == .brand { return .actionFill }
    return .adaptive(fillRGB, fillRGB, highLight: strong, highDark: strong)
  }
  private var strong: UInt32 {
    switch tone {
    case .cat, .brand: 0x45218B
    case .dog: 0xFFEB38
    case .balanced: 0x332D47
    }
  }
  var ink: Color {
    let light: UInt32
    switch tone {
    case .cat: light = ramp(0xD4C6FA, 0xC8A8FF)
    case .dog: return .adaptive(0x655002, ramp(0xFFEF92, 0xFFDF2C), highLight: 0x3A2C00, highDark: 0xFFF4A3)
    case .balanced: light = 0xD6D6E8
    case .brand: return .accentInk
    }
    return .adaptive(fillRGB, light, highLight: strong, highDark: 0xFFF5EF)
  }
  var wash: Color {
    switch tone {
    case .cat: .adaptive(ramp(0xF5F1FD, 0xEDE4FF), 0x322448)
    case .dog: .adaptive(ramp(0xFFF8C7, 0xFFEB74), 0x423802)
    case .balanced: .adaptive(0xEDEDF7, 0x343147)
    case .brand: .accentWash
    }
  }
}

private enum InterestPaletteKey: EnvironmentKey {
  static let defaultValue = InterestPalette(nil)
}
extension EnvironmentValues {
  var interestPalette: InterestPalette {
    get { self[InterestPaletteKey.self] }
    set { self[InterestPaletteKey.self] = newValue }
  }
}

/// An icon is visible outside the app. Keep the opt-in local to this account
/// and installation. No write to the account's affinity or to its camp.
@MainActor final class InterestIconSync: ObservableObject {
  @Published private(set) var enabled = false
  @Published private(set) var error = false
  @Published private(set) var changing = false
  private var preference: String?
  private var tone: InterestPalette.Tone = .brand
  private var pending: Task<Void, Never>?
  private var active = false
  var supported: Bool { UIApplication.shared.supportsAlternateIcons }

  static func preferenceKey(namespace: String, account: String) -> String {
    let digest = SHA256.hash(data: Data((namespace + "|" + account).utf8))
    return "followInterestIcon." + Data(digest).base64EncodedString()
  }

  func update(key: String?, tone: InterestPalette.Tone, active: Bool) {
    if key != preference {
      preference = key
      enabled = key.map { UserDefaults.standard.bool(forKey: $0) } ?? false
      error = false
    }
    self.tone = tone
    self.active = active
    schedule()
  }

  func setEnabled(_ value: Bool) {
    guard let preference else { return }
    UserDefaults.standard.set(value, forKey: preference)
    enabled = value
    error = false
    schedule(immediate: true)
  }

  func schedule(immediate: Bool = false) {
    pending?.cancel()
    guard active, supported, !changing else { return }
    let app = UIApplication.shared
    let desired = enabled ? tone.iconName : nil
    guard desired != app.alternateIconName else { error = false; return }
    // Avoid a transient fallback during account/loading transitions.
    if enabled && tone == .brand { return }
    pending = Task { [weak self] in
      if !immediate {
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
      }
      guard let self, !Task.isCancelled, active, app.applicationState == .active,
        !changing, app.alternateIconName != desired else { return }
      changing = true
      let key = preference
      do {
        try await app.setAlternateIconName(desired)
        error = false
      } catch {
        if key == preference { self.error = true }
      }
      changing = false
      if key != preference || desired != (enabled ? tone.iconName : nil) { schedule() }
    }
  }
}

struct InterestIconControl: View {
  @EnvironmentObject private var sync: InterestIconSync
  @Environment(\.interestPalette) private var palette
  var body: some View {
    if sync.supported {
      Toggle(isOn: Binding(get: { sync.enabled }, set: sync.setEnabled)) {
        HStack(spacing: 12) {
          Image(sync.enabled ? palette.tone.preview : "AffinityIconBalanced")
            .resizable().scaledToFit().frame(width: 40, height: 40)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 3) {
            Text("图标跟随兴趣值")
            Text("猫系紫色、狗系黄色，均衡时恢复原色")
              .font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      .accessibilityIdentifier("settings-interest-icon")
      .disabled(sync.changing)
      if sync.error {
        Button("图标未能更新，点此重试") { sync.schedule(immediate: true) }
          .font(.footnote)
      }
    }
  }
}
