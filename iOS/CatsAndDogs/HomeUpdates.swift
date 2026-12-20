import CryptoKit
import Foundation
import SwiftUI

struct HomeUpdate: Decodable, Identifiable, Equatable {
  let id: String
  let authorName: String
  let createdAt: Double
  var authorId: String? = nil
  var authorAvatar: String?

  // Old servers may omit the stable ID. Names are unique within the room.
  static func avatars(for updates: [HomeUpdate]) -> [HomeUpdate] {
    var authors = Set<String>()
    var faces = [HomeUpdate]()
    for item in updates {
      let key = item.authorId.flatMap { $0.isEmpty ? nil : "id:" + $0 } ?? "name:" + item.authorName
      if authors.insert(key).inserted { faces.append(item) }
      if faces.count == 3 { break }
    }
    return faces
  }
  var position: HomePosition { .init(time: createdAt, id: id) }
}

struct HomePosition: Codable, Equatable, Comparable {
  let time: Double
  let id: String
  static func < (lhs: Self, rhs: Self) -> Bool {
    if lhs.time != rhs.time { return lhs.time < rhs.time }
    // SQLite and Firebase both issue decimal IDs. Do not lose precision via Double.
    if lhs.id.utf8.count != rhs.id.utf8.count { return lhs.id.utf8.count < rhs.id.utf8.count }
    return lhs.id < rhs.id
  }
}

// The watermark advances on every authorized general feed, even when nobody
// qualifies. Following an author must not manufacture updates for old posts.
struct HomeUpdateLedger: Codable, Equatable {
  private(set) var latest: HomePosition?
  private(set) var pending = [String]()
  private var openedAhead = [String]()

  mutating func accept(newest: HomePosition?, candidates: [HomeUpdate]) -> [HomeUpdate] {
    let previous = latest
    let retained = Set(pending)
    let opened = Set(openedAhead)
    var seen = Set<String>()
    var result = [HomeUpdate]()
    for item in candidates.prefix(40) where item.createdAt.isFinite && item.createdAt > 0 {
      guard !item.id.isEmpty, item.id.utf8.count <= 20, item.id.utf8.allSatisfy({ (48...57).contains($0) }),
            seen.insert(item.id).inserted else { continue }
      if let previous, !opened.contains(item.id), retained.contains(item.id) || previous < item.position {
        result.append(item)
      }
      latest = max(latest ?? item.position, item.position)
    }
    let head = newest ?? HomePosition(time: 0, id: "0")
    latest = max(latest ?? head, head)
    result.sort { $0.position > $1.position }
    pending = result.map(\.id)
    openedAhead.removeAll { seen.contains($0) }
    return result
  }

  mutating func dismiss(_ ids: Set<String>) {
    pending.removeAll { ids.contains($0) }
  }

  mutating func opened(_ position: HomePosition) {
    pending.removeAll { $0 == position.id }
    // A deep link can load the detail before the corresponding home read.
    if let latest, position > latest, !openedAhead.contains(position.id) {
      openedAhead = Array((openedAhead + [position.id]).suffix(40))
    }
  }
}

// Persist only IDs and one publication timestamp, never names, text or media.
// The authenticated feed must re-authorize every ID before showing it.
struct HomeUpdateInbox {
  private var file: URL?
  private var ledger = HomeUpdateLedger()

  mutating func bind(namespace: String, account: String, directory: URL? = nil) {
    let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    let key = SHA256.hash(data: Data((namespace + "|" + account).utf8)).map { String(format: "%02x", $0) }.joined()
    let url = base?.appendingPathComponent("home-updates-" + key + ".plist")
    guard file != url else { return }
    file = url
    ledger = url.flatMap { try? Data(contentsOf: $0) }
      .flatMap { try? PropertyListDecoder().decode(HomeUpdateLedger.self, from: $0) } ?? HomeUpdateLedger()
  }

  mutating func accept(newest: HomePosition?, candidates: [HomeUpdate]) -> [HomeUpdate] {
    let previous = ledger
    let updates = ledger.accept(newest: newest, candidates: candidates)
    if ledger != previous { persist() }
    return updates
  }

  mutating func opened(_ position: HomePosition) {
    let previous = ledger
    ledger.opened(position)
    if ledger != previous { persist() }
  }

  mutating func dismiss(_ ids: Set<String>) {
    let previous = ledger
    ledger.dismiss(ids)
    if ledger != previous { persist() }
  }

  mutating func erase() {
    if let file { try? FileManager.default.removeItem(at: file) }
    self = Self()
  }

  private func persist() {
    guard let file else { return }
    do {
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try PropertyListEncoder().encode(ledger).write(to: file, options: [.atomic, .completeFileProtection])
    } catch {
      // Continue with the current session if protected storage is unavailable.
    }
  }
}

struct HomeUpdateButton: View {
  @Environment(\.interestPalette) private var palette
  @EnvironmentObject private var store: Store
  @State private var opening = false
  let updates: [HomeUpdate]

  var body: some View {
    let faces = HomeUpdate.avatars(for: updates)
    Button {
      guard !opening, !updates.isEmpty else { return }
      opening = true
      let batch = updates.map(\.id)
      Task {
        defer { opening = false }
        await store.openHomeUpdate(batch)
      }
    } label: {
      HStack(spacing: 6) {
        Group {
          if opening { ProgressView().tint(palette.onFill).controlSize(.small) }
          else { Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold)) }
        }.frame(width: 18, height: 18)
        HStack(spacing: -8) {
          ForEach(Array(faces.enumerated()), id: \.element.id) { index, author in
            Avatar(name: author.authorName, avatar: author.authorAvatar, size: 28)
              .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.white, lineWidth: 1.5) }
              .zIndex(Double(faces.count - index))
          }
        }.dynamicTypeSize(...DynamicTypeSize.large)
      }
      .foregroundStyle(palette.onFill)
      .padding(.leading, 11).padding(.trailing, 9).padding(.vertical, 5)
      .background(palette.fill, in: Capsule())
      .shadow(color: .black.opacity(0.16), radius: 6, y: 3)
      .frame(minHeight: 44).contentShape(Capsule())
    }
    .buttonStyle(.plain).disabled(opening)
    .accessibilityLabel("有新帖，刷新并查看")
    .accessibilityIdentifier("home-updates")
    .padding(.top, 4)
  }
}
