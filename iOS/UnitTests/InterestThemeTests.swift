import UIKit
import XCTest
@testable import CatsAndDogs

final class InterestThemeTests: XCTestCase {
  private func palette(_ cat: Int, camp: String, samples: Int = 5) -> InterestPalette {
    InterestPalette(PetAffinity(cat: cat, dog: 100 - cat, samples: samples, camp: camp))
  }

  func testOnlyValidatedServerCampsSelectAnAlternateIcon() {
    XCTAssertNil(InterestPalette(nil).tone.iconName)
    XCTAssertNil(palette(50, camp: "balanced").tone.iconName)
    XCTAssertNil(palette(100, camp: "exploring", samples: 1).tone.iconName)
    XCTAssertNil(palette(101, camp: "cat").tone.iconName)
    XCTAssertNil(palette(100, camp: "cat", samples: 2).tone.iconName)
    XCTAssertEqual(palette(60, camp: "cat").tone.iconName, "AppIconCat")
    XCTAssertEqual(palette(25, camp: "dog").tone.iconName, "AppIconDog")
    XCTAssertEqual(palette(70, camp: "cat").tone, palette(95, camp: "cat").tone)
    XCTAssertNotEqual(palette(70, camp: "cat").fillRGB, palette(95, camp: "cat").fillRGB)
    XCTAssertNotEqual(palette(10, camp: "dog").fillRGB, palette(30, camp: "dog").fillRGB)
  }

  func testProminentLabelAndBackgroundContrast() {
    for percent in 0...100 {
      let camp = percent > 55 ? "cat" : (percent < 45 ? "dog" : "balanced")
      let theme = palette(percent, camp: camp)
      func luminance(_ c: UInt32) -> Double {
        func linear(_ shift: Int) -> Double {
          let value = Double((c >> shift) & 255) / 255.0
          return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
      }
      let a = luminance(theme.fillRGB), b = luminance(theme.onFillRGB)
      if camp == "dog" {
        XCTAssertGreaterThanOrEqual((theme.fillRGB >> 8) & 255, 215)
        XCTAssertLessThan(theme.fillRGB & 255, 120)
        XCTAssertLessThan(b, a)
      }
      XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5, "cat = \(percent)")
    }
  }

  @MainActor func testIconPreferenceIsPrivateToTheUserAndService() {
    let a = InterestIconSync.preferenceKey(namespace: "public", account: "reader-one")
    XCTAssertFalse(a.contains("reader-one"))
    XCTAssertNotEqual(a, InterestIconSync.preferenceKey(namespace: "public", account: "reader-two"))
    XCTAssertNotEqual(a, InterestIconSync.preferenceKey(namespace: "sandbox", account: "reader-one"))
  }

  @MainActor func testAppBundlesAlternateIconsAndPreviews() throws {
    // Bundle resolves qualified keys for the current device. Inspect the
    // compiled plist itself to verify both idioms even on an iPhone.
    let data = try Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Info.plist"))
    let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
      let icons = try XCTUnwrap(info[key] as? [String: Any])
      let alternates = try XCTUnwrap(icons["CFBundleAlternateIcons"] as? [String: Any])
      XCTAssertEqual(Set(alternates.keys), ["AppIconCat", "AppIconDog"])
    }
    for tone in [InterestPalette.Tone.cat, .dog, .balanced] {
      XCTAssertNotNil(UIImage(named: tone.preview))
    }
  }
}
