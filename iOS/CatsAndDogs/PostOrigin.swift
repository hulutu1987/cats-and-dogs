import CoreLocation
import MapKit
import SwiftUI

enum PostingDevice {
  static let model: String = {
    #if targetEnvironment(simulator)
    let identifier = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
    #else
    var system = utsname()
    guard uname(&system) == 0 else { return UIDevice.current.model }
    let identifier = withUnsafeBytes(of: &system.machine) { bytes in
      String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
    #endif
    if let name = modelNames[identifier] { return name }
    // Unknown hardware keeps its product identifier. Never use the owner's device name.
    return identifier.hasPrefix("iPhone") || identifier.hasPrefix("iPad") ? identifier : UIDevice.current.model
  }()

  // Hardware identifiers and marketing names from Xcode's device type specifications.
  private static let modelNames: [String: String] = [
    "iPhone19,2": "iPhone 18 Pro",
    "iPhone19,3": "iPhone 18 Pro Max",
    "iPhone19,4": "iPhone Duo",
    "iPhone18,1": "iPhone 17 Pro",
    "iPhone18,2": "iPhone 17 Pro Max",
    "iPhone18,5": "iPhone 17e",
    "iPhone18,4": "iPhone Air",
    "iPhone18,3": "iPhone 17",
    "iPhone17,1": "iPhone 16 Pro",
    "iPhone17,2": "iPhone 16 Pro Max",
    "iPhone17,5": "iPhone 16e",
    "iPhone17,3": "iPhone 16",
    "iPhone17,4": "iPhone 16 Plus",
    "iPhone16,1": "iPhone 15 Pro",
    "iPhone16,2": "iPhone 15 Pro Max",
    "iPhone15,4": "iPhone 15",
    "iPhone15,5": "iPhone 15 Plus",
    "iPhone15,2": "iPhone 14 Pro",
    "iPhone15,3": "iPhone 14 Pro Max",
    "iPhone14,7": "iPhone 14",
    "iPhone14,8": "iPhone 14 Plus",
    "iPhone14,6": "iPhone SE (3rd generation)",
    "iPhone14,2": "iPhone 13 Pro",
    "iPhone14,3": "iPhone 13 Pro Max",
    "iPhone14,5": "iPhone 13",
    "iPhone14,4": "iPhone 13 mini",
    "iPhone13,3": "iPhone 12 Pro",
    "iPhone13,4": "iPhone 12 Pro Max",
    "iPhone13,2": "iPhone 12",
    "iPhone13,1": "iPhone 12 mini",
    "iPhone12,8": "iPhone SE (2nd generation)",
    "iPhone12,3": "iPhone 11 Pro",
    "iPhone12,5": "iPhone 11 Pro Max",
    "iPhone12,1": "iPhone 11",
    "iPhone11,8": "iPhone Xʀ",
    "iPhone11,2": "iPhone Xs",
    "iPhone11,4": "iPhone Xs Max",
    "iPhone10,6": "iPhone X",
    "iPhone10,4": "iPhone 8",
    "iPhone10,5": "iPhone 8 Plus",
    "iPhone9,1": "iPhone 7",
    "iPhone9,2": "iPhone 7 Plus",
    "iPhone8,4": "iPhone SE (1st generation)",
    "iPhone8,1": "iPhone 6s",
    "iPhone8,2": "iPhone 6s Plus",
    "iPad19,2": "iPad mini (A20 Pro)",
    "iPad17,4": "iPad Pro 13-inch (M5)",
    "iPad17,2": "iPad Pro 11-inch (M5)",
    "iPad16,4": "iPad Pro 11-inch (M4)",
    "iPad16,6": "iPad Pro 13-inch (M4)",
    "iPad16,11": "iPad Air 13-inch (M4)",
    "iPad16,9": "iPad Air 11-inch (M4)",
    "iPad15,7": "iPad (A16)",
    "iPad15,5": "iPad Air 13-inch (M3)",
    "iPad15,3": "iPad Air 11-inch (M3)",
    "iPad14,9": "iPad Air 11-inch (M2)",
    "iPad14,11": "iPad Air 13-inch (M2)",
    "iPad16,2": "iPad mini (A17 Pro)",
    "iPad14,4": "iPad Pro (11-inch) (4th generation) (16GB)",
    "iPad14,3": "iPad Pro (11-inch) (4th generation)",
    "iPad14,5": "iPad Pro (12.9-inch) (6th generation)",
    "iPad13,18": "iPad (10th generation)",
    "iPad13,17": "iPad Air (5th generation)",
    "iPad14,1": "iPad mini (6th generation)",
    "iPad13,5": "iPad Pro (11-inch) (3rd generation)",
    "iPad13,10": "iPad Pro (12.9-inch) (5th generation)",
    "iPad12,2": "iPad (9th generation)",
    "iPad13,2": "iPad Air (4th generation)",
    "iPad11,7": "iPad (8th generation)",
    "iPad11,3": "iPad Air (3rd generation)",
    "iPad11,1": "iPad mini (5th generation)",
    "iPad8,9": "iPad Pro (11-inch) (2nd generation)",
    "iPad8,12": "iPad Pro (12.9-inch) (4th generation)",
    "iPad8,1": "iPad Pro (11-inch) (1st generation)",
    "iPad8,5": "iPad Pro (12.9-inch) (3rd generation)",
    "iPad7,12": "iPad (7th generation)",
    "iPad7,3": "iPad Pro (10.5-inch)",
    "iPad7,1": "iPad Pro (12.9-inch) (2nd generation)",
    "iPad7,6": "iPad (6th generation)",
    "iPad6,4": "iPad Pro (9.7-inch)",
    "iPad6,8": "iPad Pro (12.9-inch) (1st generation)",
    "iPad6,12": "iPad (5th generation)",
    "iPad5,4": "iPad Air 2",
    "iPad5,1": "iPad mini 4",
    "iPhone11,6": "iPhone Xs Max",
  ]
}

struct PostOriginLine: View {
  let model: String?
  let city: String?
  let date: Date?

  init(model: String?, city: String?, date: Date? = nil) {
    self.model = model
    self.city = city
    self.date = date
  }

  init(post: Post) {
    self.init(model: post.deviceModel, city: post.locationCity, date: Date(timeIntervalSince1970: post.createdAt))
  }

  private static let minute: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = .autoupdatingCurrent
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter
  }()

  var body: some View {
    let parts = [model, city, date.map { Self.minute.string(from: $0) }]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    if !parts.isEmpty {
      Text(verbatim: parts.joined(separator: " · "))
        .font(.caption).foregroundStyle(Color.mutedInk).multilineTextAlignment(.leading)
        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("post-origin")
    }
  }
}

struct PostCityChoice: Equatable {
  enum Mode: String, Codable { case manual, automatic, omitted }
  var city: String?
  var mode: Mode?
}

@MainActor private final class PostCityLookup: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
  @Published private(set) var busy = false
  @Published private(set) var message = ""
  @Published private(set) var resolved: String?
  private var manager: CLLocationManager?
  private var lookup: Task<Void, Never>?
  private var deadline: Task<Void, Never>?
  private var requested = false

  func begin() {
    cancel()
    message = ""
    let manager = CLLocationManager()
    self.manager = manager
    busy = true
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyReduced
    if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    else { locationManagerDidChangeAuthorization(manager) }
  }

  func cancel() {
    manager?.delegate = nil
    manager?.stopUpdatingLocation()
    manager = nil
    requested = false
    lookup?.cancel(); lookup = nil
    deadline?.cancel(); deadline = nil
    busy = false
    message = ""
    resolved = nil
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    guard self.manager === manager else { return }
    switch manager.authorizationStatus {
    case .authorizedAlways, .authorizedWhenInUse:
      guard !requested else { return }
      requested = true
      deadline = Task { [weak self] in
        try? await Task.sleep(nanoseconds: 18_000_000_000)
        guard !Task.isCancelled else { return }
        self?.fail("暂时无法取得城市。可以继续发布，或稍后重试。")
      }
      manager.requestLocation()
    case .notDetermined: break
    default: fail("尚未获准定位，可直接发布。你也可以在系统设置中允许定位。")
    }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard self.manager === manager, lookup == nil,
          let fix = locations.last, fix.horizontalAccuracy >= 0,
          abs(fix.timestamp.timeIntervalSinceNow) < 600 else { return }
    // Pass only a coarse point to Apple's address service, even if precise access was granted.
    let latitude = (fix.coordinate.latitude * 100).rounded() / 100
    let longitude = (fix.coordinate.longitude * 100).rounded() / 100
    let area = CLLocation(latitude: latitude, longitude: longitude)
    lookup = Task { [weak self] in
      do {
        let city: String?
        if #available(iOS 26, *) {
          let request = MKReverseGeocodingRequest(location: area)
          city = try await request?.mapItems.first?.addressRepresentations?.cityName
        } else {
          city = try await CLGeocoder().reverseGeocodeLocation(area).first?.locality
        }
        try Task.checkCancellation()
        guard let name = city?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name.unicodeScalars.count <= 80,
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
          self?.fail("附近没有可显示的城市。你可以继续发布。"); return
        }
        self?.cancel()
        self?.resolved = name
      } catch {
        if !Task.isCancelled { self?.fail("未能识别城市。请稍后重试，或直接发布。") }
      }
    }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    if self.manager === manager { fail("暂时无法取得城市。你可以继续发布。") }
  }

  private func fail(_ text: String) { cancel(); message = text }
}

struct PostOriginPicker: View {
  @Binding var choice: PostCityChoice
  @Binding var locating: Bool
  @AppStorage private var automatic: Bool
  @StateObject private var lookup = PostCityLookup()
  @State private var requestedMode: PostCityChoice.Mode = .manual
  @Environment(\.isEnabled) private var enabled
  @Environment(\.scenePhase) private var phase

  init(choice: Binding<PostCityChoice>, locating: Binding<Bool>, preferenceKey: String) {
    _choice = choice
    _locating = locating
    _automatic = AppStorage(wrappedValue: false, preferenceKey)
  }

  private func request(_ mode: PostCityChoice.Mode) {
    requestedMode = mode
    lookup.begin()
  }

  private func omit() {
    lookup.cancel()
    choice = PostCityChoice(mode: .omitted)
  }

  private func setAutomatic(_ on: Bool) {
    automatic = on
    if on {
      if choice.city == nil { request(.automatic) }
    } else if choice.mode == .automatic || (lookup.busy && requestedMode == .automatic) {
      lookup.cancel()
      choice = PostCityChoice()
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      PostOriginLine(model: PostingDevice.model, city: choice.city)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 16) { cityAction; Spacer(minLength: 0); automaticSwitch.fixedSize() }
        VStack(alignment: .leading, spacing: 0) { cityAction; automaticSwitch }
      }
      Text(lookup.message.isEmpty
           ? "开启后，新帖和转发会自动显示所在城市。发布前可单独移除。"
           : lookup.message)
        .font(.caption).foregroundStyle(Color.mutedInk).fixedSize(horizontal: false, vertical: true)
    }
    .font(.subheadline).buttonStyle(.borderless)
    .onAppear {
      guard enabled else { return }
      // A reopened draft must never reuse a city from an earlier automatic lookup.
      if choice.mode == .automatic { choice = PostCityChoice() }
      if automatic, choice.city == nil, choice.mode != .omitted { request(.automatic) }
    }
    .onChange(of: phase) { _, phase in
      guard phase == .active, enabled, choice.mode == .automatic else { return }
      let status = CLLocationManager().authorizationStatus
      if !automatic || (status != .authorizedAlways && status != .authorizedWhenInUse) {
        omit()
      }
    }
    .onChange(of: lookup.busy) { _, busy in locating = busy }
    .onChange(of: lookup.resolved) { _, result in
      if let result, requestedMode == .manual || automatic {
        choice = PostCityChoice(city: result, mode: requestedMode)
      }
    }
    .onDisappear { lookup.cancel(); locating = false }
  }

  private var automaticSwitch: some View {
    Toggle("自动添加城市", isOn: Binding(get: { automatic }, set: setAutomatic))
      .accessibilityIdentifier("origin-auto")
  }

  @ViewBuilder private var cityAction: some View {
    if choice.city != nil {
      Button(action: omit) { Label("移除城市", systemImage: "location.slash").tapTarget() }
        .accessibilityIdentifier("origin-remove")
    } else if lookup.busy {
      Button(action: omit) { Label("正在定位 · 取消", systemImage: "location").tapTarget() }
        .accessibilityIdentifier("origin-cancel")
    } else {
      Button { request(.manual) } label: { Label("添加所在城市", systemImage: "location").tapTarget() }
        .accessibilityHint("只将城市名称随这篇帖子发布。").accessibilityIdentifier("origin-add")
    }
  }
}
